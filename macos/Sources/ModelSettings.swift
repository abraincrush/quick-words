import AppKit

struct ModelConfig: Codable, Equatable {
    var baseURL = "https://api.deepseek.com"
    var model = "deepseek-flash"

    func validated() throws -> ModelConfig {
        let raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: raw), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              !raw.contains(where: { $0.isWhitespace }),
              !parts.path.contains("..") else {
            throw AIError.message("填写 HTTPS 接口基础地址，例如 https://api.deepseek.com；不要包含密钥、查询参数或 /chat/completions。")
        }
        parts.scheme = "https"; parts.host = host.lowercased()
        if parts.port == 443 { parts.port = nil }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard !parts.path.hasSuffix("/chat/completions") else {
            throw AIError.message("请填写接口基础地址，不要包含 /chat/completions。")
        }
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 120, !name.contains(where: { $0.isWhitespace }),
              let normalized = parts.url?.absoluteString else { throw AIError.message("请填写有效的模型名称。") }
        return ModelConfig(baseURL: normalized, model: name)
    }
    var endpoint: URL { URL(string: baseURL + "/chat/completions")! }
    var isDefaultProvider: Bool { baseURL == "https://api.deepseek.com" }
}

final class ModelSettings {
    let file: URL
    init(folder: URL) { file = folder.appendingPathComponent("model-settings.json") }
    func load() throws -> ModelConfig {
        guard FileManager.default.fileExists(atPath: file.path) else { return ModelConfig() }
        guard let data = try? Data(contentsOf: file), let config = try? JSONDecoder().decode(ModelConfig.self, from: data) else {
            throw AIError.message("模型设置无法读取，请从菜单重新保存模型设置；词本不受影响。")
        }
        return try config.validated()
    }
    func save(_ config: ModelConfig) throws {
        let checked = try config.validated()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(checked).write(to: file, options: .atomic)
    }
}

final class ModelSettingsPanel: NSObject, NSTextFieldDelegate {
    private let window: NSWindow
    private let endpoint = NSTextField()
    private let model = NSTextField()
    private let secret = NSSecureTextField()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let advanced = NSButton(checkboxWithTitle: "自定义兼容接口", target: nil, action: nil)
    private let settings: ModelSettings
    private let endpointLabel = NSTextField(labelWithString: "基础地址")
    private let modelLabel = NSTextField(labelWithString: "模型")
    private var initial = ModelConfig()
    var onSaved: (() -> Void)?

    init(settings: ModelSettings) {
        self.settings = settings
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 330), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "模型与密钥"; window.isReleasedWhenClosed = false; window.center()
        let content = window.contentView!
        let intro = NSTextField(wrappingLabelWithString: "默认使用 DeepSeek。粘贴一次密钥即可；换电脑时在新电脑重新填写。")
        intro.frame = NSRect(x: 24, y: 267, width: 412, height: 42); intro.font = .systemFont(ofSize: 13)
        let label = NSTextField(labelWithString: "API 密钥")
        label.frame = NSRect(x: 24, y: 233, width: 90, height: 20)
        secret.frame = NSRect(x: 113, y: 229, width: 323, height: 26)
        secret.placeholderString = "新密钥；已有密钥时留空保留"
        secret.setAccessibilityLabel("API 密钥，输入后保存到系统钥匙串")
        status.frame = NSRect(x: 113, y: 195, width: 323, height: 30); status.font = .systemFont(ofSize: 11); status.textColor = .secondaryLabelColor
        advanced.frame = NSRect(x: 24, y: 163, width: 240, height: 22); advanced.target = self; advanced.action = #selector(toggleAdvanced)
        endpointLabel.frame = NSRect(x: 24, y: 130, width: 80, height: 20)
        endpoint.frame = NSRect(x: 113, y: 126, width: 323, height: 26); endpoint.delegate = self
        modelLabel.frame = NSRect(x: 24, y: 96, width: 80, height: 20)
        model.frame = NSRect(x: 113, y: 92, width: 323, height: 26)
        message.frame = NSRect(x: 24, y: 45, width: 412, height: 42); message.font = .systemFont(ofSize: 11); message.textColor = .secondaryLabelColor
        let remove = NSButton(title: "移除密钥", target: self, action: #selector(removeKey)); remove.bezelStyle = .rounded
        remove.frame = NSRect(x: 19, y: 11, width: 100, height: 28)
        let save = NSButton(title: "保存", target: self, action: #selector(saveSettings)); save.bezelStyle = .rounded; save.keyEquivalent = "\r"
        save.frame = NSRect(x: 351, y: 11, width: 90, height: 28)
        for view in [intro, label, secret, status, advanced, endpointLabel, endpoint, modelLabel, model, message, remove, save] { content.addSubview(view) }
    }

    func show() {
        do { initial = try settings.load(); message.stringValue = "密钥仅存放在本机钥匙串，不进入词本、备份或 Git。" }
        catch { initial = ModelConfig(); message.stringValue = error.localizedDescription }
        endpoint.stringValue = initial.baseURL; model.stringValue = initial.model; secret.stringValue = ""
        advanced.state = initial == ModelConfig() ? .off : .on
        updateFields(); updateStatus()
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); window.makeFirstResponder(secret)
    }

    private func current() throws -> ModelConfig {
        try ModelConfig(baseURL: endpoint.stringValue, model: model.stringValue).validated()
    }
    private func updateFields() {
        for view in [endpointLabel, endpoint, modelLabel, model] { view.isHidden = advanced.state == .off }
    }
    private func updateStatus() {
        guard let config = try? current() else { status.stringValue = "保存前请检查接口地址。"; return }
        status.stringValue = APIKeychain.hasKey(for: config) ? "已保存密钥 · 系统钥匙串" : "此接口尚未保存密钥"
    }
    @objc private func toggleAdvanced() {
        if advanced.state == .off { endpoint.stringValue = ModelConfig().baseURL; model.stringValue = ModelConfig().model }
        updateFields(); updateStatus()
    }
    func controlTextDidChange(_ obj: Notification) { updateStatus() }
    @objc private func saveSettings() {
        do {
            let config = try current()
            let key = secret.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { try APIKeychain.save(key, for: config) }
            else if !APIKeychain.hasKey(for: config) { throw AIError.message("请为这个接口填写密钥。切换接口不会自动带走原来的密钥。") }
            try settings.save(config)
            secret.stringValue = ""; updateStatus(); window.orderOut(nil); onSaved?()
        } catch { message.stringValue = error.localizedDescription }
    }
    @objc private func removeKey() {
        do {
            let config = try current()
            let alert = NSAlert(); alert.messageText = "移除这个接口的密钥？"; alert.informativeText = "词本和已保存解释不会删除。之后使用 AI 时需要重新填写密钥。"
            alert.addButton(withTitle: "移除"); alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            try APIKeychain.remove(for: config); secret.stringValue = ""; updateStatus(); message.stringValue = "密钥已从本机钥匙串移除。"
        } catch { message.stringValue = error.localizedDescription }
    }
}
