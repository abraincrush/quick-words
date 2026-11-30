import Foundation

@main struct ConfigAndTextTests {
    static func main() throws {
        let input = ModelConfig(baseURL: "https://EXAMPLE.com:443/v1/", model: " example-model ")
        let config = try input.validated()
        precondition(config.baseURL == "https://example.com/v1" && config.model == "example-model")
        precondition(config.endpoint.absoluteString == "https://example.com/v1/chat/completions")
        precondition(!config.isDefaultProvider && ModelConfig().isDefaultProvider)
        for url in ["http://example.com", "https://user:secret@example.com", "https://example.com?key=test",
                    "https://example.com/#fragment", "https://example.com/chat/completions", "https://example.com/chat/completions/", "file:///tmp/model"] {
            do { _ = try ModelConfig(baseURL: url, model: "test").validated(); preconditionFailure("Accepted unsafe endpoint") }
            catch { }
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("quickwords-config-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let settings = ModelSettings(folder: temporary)
        let initial = try settings.load(); precondition(initial == ModelConfig())
        try settings.save(config)
        let reloaded = try settings.load(); precondition(reloaded == config)
        let saved = try String(contentsOf: settings.file, encoding: .utf8)
        precondition(!saved.contains("key") && !saved.contains("secret"))
        let one = ScreenText.choices(word: "campaign on", text: "People were listening. Candidates campaign on better transport. The debate continues.", forms: [])
        precondition(one.count == 1 && one[0].sentence == "Candidates campaign on better transport.")
        let multiple = ScreenText.choices(word: "campaign", text: "A campaign begins. Another campaign ends.", forms: [])
        precondition(multiple.count == 2)
        precondition(ScreenText.choices(word: "art", text: "A partial answer remains.", forms: []).isEmpty)
        precondition(ScreenText.choices(word: "exploit", text: "They are exploiting a feature.", forms: ["exploiting"]).count == 1)
        print("PASS: HTTPS provider validation, key-free settings, OCR sentence/ambiguity selection")
    }
}
