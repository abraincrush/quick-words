import Foundation
import Security
import LocalAuthentication

enum AIError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let message) = self { return message }; return nil }
}
enum APIKeychain {
    private static let service = "app.quickwords.api"
    private static func query(_ config: ModelConfig, legacy: Bool = false) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: legacy ? "local.cjf.quickwords.deepseek" : service,
         kSecAttrAccount as String: legacy ? "api.deepseek.com" : config.baseURL]
    }
    static func hasKey(for config: ModelConfig) -> Bool {
        for legacy in config.isDefaultProvider ? [false, true] : [false] {
            var q = query(config, legacy: legacy)
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            q[kSecReturnAttributes as String] = true
            let authentication = LAContext(); authentication.interactionNotAllowed = true
            q[kSecUseAuthenticationContext as String] = authentication
            let status = SecItemCopyMatching(q as CFDictionary, nil)
            if status == errSecSuccess || status == errSecInteractionNotAllowed { return true }
        }
        return false
    }
    static func read(for config: ModelConfig) throws -> String {
        for legacy in config.isDefaultProvider ? [false, true] : [false] {
            var q = query(config, legacy: legacy)
            q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &item)
            if status == errSecItemNotFound { continue }
            guard status == errSecSuccess, let data = item as? Data,
                  let key = String(data: data, encoding: .utf8), !key.isEmpty else {
                throw AIError.message("暂时无法读取钥匙串中的密钥。请允许系统授权，或在“模型与密钥”中重新填写。")
            }
            return key
        }
        throw AIError.message("这个接口尚未设置密钥。请从菜单栏“词 → 模型与密钥”中填写。")
    }
    static func save(_ key: String, for config: ModelConfig) throws {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 8, clean.count <= 4096, !clean.contains(where: { $0.isWhitespace }) else {
            throw AIError.message("请填写完整密钥，不要包含空格或换行。")
        }
        let data = Data(clean.utf8); let q = query(config)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = q; insert[kSecValueData as String] = data
            insert[kSecAttrLabel as String] = "Quick Words · " + config.baseURL
            guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { throw AIError.message("无法将密钥保存到系统钥匙串。") }
        } else if status != errSecSuccess { throw AIError.message("无法更新钥匙串中的密钥。") }
    }
    static func remove(for config: ModelConfig) throws {
        // The legacy key is the same default-provider credential from pre-portable versions.
        for legacy in config.isDefaultProvider ? [false, true] : [false] {
            let status = SecItemDelete(query(config, legacy: legacy) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw AIError.message("无法移除钥匙串中的密钥。") }
        }
    }
}
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
final class DeepSeekClient {
    struct Envelope: Decodable {
        struct Choice: Decodable { struct Message: Decodable { let content: String? }; let message: Message; let finish_reason: String? }
        let choices: [Choice]
    }
    static func explain(word: String, context: String, title: String, selectedSentence: String = "", configuration: ModelConfig = ModelConfig()) async throws -> AIExplanation {
        guard let promptURL = Bundle.main.url(forResource:"AI-prompt",withExtension:"txt"), let prompt = try? String(contentsOf:promptURL,encoding:.utf8) else { throw AIError.message("缺少解释提示词文件。") }
        let provider = try configuration.validated()
        let key = try APIKeychain.read(for: provider)
        let input = ["word":String(word.prefix(200)), "source_title":String(title.prefix(180)), "context":String(context.prefix(3500)), "selected_sentence":String(selectedSentence.prefix(2000))]
        let inputText = String(data:try JSONSerialization.data(withJSONObject:input,options:[.sortedKeys]),encoding:.utf8)!
        var payload: [String: Any] = ["model":provider.model, "messages":[["role":"system","content":prompt],["role":"user","content":inputText]], "response_format":["type":"json_object"], "stream":false, "max_tokens":3200, "temperature":0.3]
        if provider.isDefaultProvider { payload["thinking"] = ["type":"disabled"] }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 35; config.timeoutIntervalForResource = 65
        config.urlCache = nil; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: provider.endpoint)
        request.httpMethod = "POST"; request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue("Bearer " + key,forHTTPHeaderField:"Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject:payload)
        let data: Data; let response: URLResponse
        do { (data,response) = try await session.data(for:request) }
        catch is CancellationError { throw CancellationError() }
        catch { throw AIError.message("连接模型接口失败，请检查网络后重试。") }
        guard let http = response as? HTTPURLResponse else { throw AIError.message("没有收到有效的接口响应。") }
        guard http.statusCode == 200 else {
            let messages = [401:"API 密钥未通过验证。",402:"模型接口账户余额不足。",403:"接口拒绝了请求。",429:"请求过于频繁，请稍后再试。",503:"模型接口暂时繁忙，请稍后再试。"]
            throw AIError.message(messages[http.statusCode] ?? "接口暂时无法完成请求（HTTP \(http.statusCode)）。")
        }
        guard data.count <= 300_000, let envelope = try? JSONDecoder().decode(Envelope.self,from:data), let choice = envelope.choices.first, choice.finish_reason == "stop", let content = choice.message.content?.trimmingCharacters(in:.whitespacesAndNewlines), !content.isEmpty, content.count <= 20000, let json = content.data(using:.utf8), let result = try? JSONDecoder().decode(AIExplanation.self,from:json) else { throw AIError.message("AI 返回的解释不完整，请重试。") }
        guard !result.short_meaning.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, result.short_meaning.count <= 36, BriefMeaning.containsChinese(result.short_meaning), !result.native_intuition.isEmpty, !result.why_this_word.isEmpty else { throw AIError.message("AI 未返回可用的简短中文语境释义，请重试。") }
        guard let basic = result.basic_meaning?.trimmingCharacters(in: .whitespacesAndNewlines),
              !basic.isEmpty, BriefMeaning.containsChinese(basic) else {
            throw AIError.message("AI 尚未补全词性和基本词义，请点“重新解释”重试。")
        }
        return result
    }
}

struct SavedAI: Codable, Equatable {
    let explanation: AIExplanation
    let context: String
    let source: String
    let generatedAt: Date
    var sentence: String? = nil
}
