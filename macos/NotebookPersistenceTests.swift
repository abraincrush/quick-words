import AppKit

// Run with run_notebook_tests.py. Every store lives under a unique temporary directory.
func notebookPersistenceTests() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("quick-words-notebook-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    var checks = 0
    func check(_ condition: Bool, _ message: String) {
        precondition(condition, message)
        checks += 1
    }
    check(StartupGuard.shouldBlock(preview: false, runningBundleIDs: ["local.cjf.quickwords"]), "Legacy app must block normal startup before store access")
    check(StartupGuard.shouldBlock(preview: false, runningBundleIDs: ["app.quickwords.desktop"]), "A second portable instance must block normal startup")
    check(!StartupGuard.shouldBlock(preview: true, runningBundleIDs: ["local.cjf.quickwords"]), "Isolated preview remains independent of legacy notebook")
    check(!StartupGuard.shouldBlock(preview: false, runningBundleIDs: ["com.example.reader"]), "Unrelated apps must not block startup")
    let explanation = AIExplanation(
        short_meaning: "利用；发挥作用",
        scene_reconstruction: "电影借助已有的恐惧系统让观众害怕。",
        sentence_translation: "恐怖作品利用一种古老的生物防御机制起作用。",
        native_intuition: "抓住某种可供利用的特性，让它为目标起作用。",
        why_this_word: "强调对已有机制的有效利用。",
        usage_feel: "这里是分析机制的书面表达，并不指剥削他人。",
        comparison: "use 更宽泛，exploit 突出把潜能发挥出来。",
        memory_hook: "把人已有的恐惧按钮按下去。",
        example_en: "The film exploits our fear of the unknown.",
        example_zh: "这部电影利用了我们对未知的恐惧。",
        uncertainty: "仍需依据宾语判断是否带负面含义。",
        basic_meaning: "exploit\nv. 利用；开发；剥削。\nn. 功绩；英勇事迹（常用复数 exploits）。")
    let detail = SavedAI(explanation: explanation,
                         context: "Earlier paragraph. Horror works by exploiting an ancient biological defence mechanism. Next paragraph.",
                         source: "本机测试来源",
                         generatedAt: Date(timeIntervalSince1970: 1_750_000_000),
                         sentence: "Horror works by exploiting an ancient biological defence mechanism.")
    let store = Store(folder: root.appendingPathComponent("primary"))
    let windowsDates = Data(#"{"version":1,"words":[{"id":"B89AFD47-B697-4B70-8A7C-F57850B21232","text":"dated","meaning":"日期测试","created":"2026-01-01T12:00:00.1234567+00:00","updated":"2026-01-01T12:00:00.123Z"}],"draftWord":"","draftMeaning":""}"#.utf8)
    check(try store.decode(windowsDates).words.count == 1, "Windows fractional ISO timestamps must import")
    try store.save("exploit", meaning: "功绩")
    try store.save("prey", meaning: "猎物")
    let old = store.book.words[0], untouched = store.book.words[1]
    try store.draft("EXPLOIT", "功绩")
    let updated = try store.saveAI(" EXPLOIT ", detail: detail)
    check(updated && store.book.words.count == 2, "Adoption must update the existing record without duplication")
    let adopted = store.book.words[0]
    check(adopted.id == old.id && adopted.created == old.created, "Adoption must retain record identity and creation date")
    check(adopted.meaning == explanation.short_meaning && adopted.ai == detail,
          "Brief meaning and full detail must be saved together")
    check(store.book.words[1] == untouched, "Adoption must not change other words")
    check(store.book.draftWord.isEmpty && store.book.draftMeaning.isEmpty && store.book.draftAI == nil && store.book.draftEditing == nil,
          "Confirmed adoption must clear the draft without requiring Return")
    let restarted = Store(folder: store.folder)
    check(restarted.book.words[0].id == old.id && restarted.book.words[0].meaning == explanation.short_meaning && restarted.book.words[0].ai == detail,
          "A restart must preserve the adopted meaning and complete explanation")

    let exported = try restarted.exportBackup()
    let imported = Store(folder: root.appendingPathComponent("import"))
    let added = try imported.importBackup(exported)
    check(added == 2 && imported.book.words[0].ai == detail && imported.book.words[0].meaning == explanation.short_meaning,
          "Export/import must preserve the AI details and adopted brief meaning")
    check(imported.exportText().contains(explanation.short_meaning), "Text export must use the adopted meaning")

    // The normal offline path first reuses an existing personal meaning, then saves on Return.
    var flow = LookupFlow()
    guard case .lookup(let token, let key) = flow.enter("exploit") else { preconditionFailure("First Return must preview") }
    let remembered = imported.book.words.first { wordKey($0.text) == key }!.meaning
    check(flow.complete(token, key: key, meaning: remembered), "Remembered AI meaning must complete lookup")
    guard case .save(let meaning) = flow.enter("exploit") else { preconditionFailure("Second Return must save") }
    try imported.save("exploit", meaning: meaning)
    check(imported.book.words[0].meaning == explanation.short_meaning && imported.book.words[0].ai == detail,
          "A later offline lookup/save must not restore the stale dictionary meaning or discard detail")

    // Full text rendering is pure: all fields and source context are retained and selectable.
    try imported.draft("another-word", "未完成的草稿")
    let beforeRendering = try imported.exportBackup()
    let text = WordDetailPanel.contents(for: imported.book.words[0]).string
    let fields = [explanation.short_meaning, explanation.scene_reconstruction,
                  explanation.sentence_translation, explanation.native_intuition,
                  explanation.why_this_word, explanation.usage_feel, explanation.comparison,
                  explanation.memory_hook, explanation.example_en, explanation.example_zh,
                  explanation.uncertainty, explanation.basic_meaning!, detail.context, detail.source, detail.sentence!]
    check(fields.allSatisfy { text.contains($0) }, "Notebook detail must include all saved explanation and context fields")
    let briefRange = text.range(of: explanation.short_meaning)!
    let basicRange = text.range(of: "词语本意")!
    let sceneRange = text.range(of: "先回到这句话里")!
    check(briefRange.lowerBound < basicRange.lowerBound && basicRange.lowerBound < sceneRange.lowerBound,
          "Basic meaning must follow contextual meaning and precede scene analysis")
    // Decode a pre-upgrade notebook with its original 11-field explanation unchanged.
    var oldPayload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(explanation)) as! [String: Any]
    oldPayload.removeValue(forKey: "basic_meaning")
    let legacyResult = try JSONDecoder().decode(AIExplanation.self, from: JSONSerialization.data(withJSONObject: oldPayload))
    check(legacyResult.basic_meaning == nil && legacyResult.short_meaning == explanation.short_meaning,
          "Old 11-field AI records must decode without losing any original meaning")
    let oldSaved = SavedAI(explanation: legacyResult, context: detail.context, source: detail.source, generatedAt: detail.generatedAt)
    let oldText = WordDetailPanel.contents(for: Word(text: "exploit", meaning: legacyResult.short_meaning, ai: oldSaved)).string
    check(!oldText.contains("词语本意") && oldText.contains(legacyResult.native_intuition),
          "Legacy records must show their original content without an empty basic-meaning heading")
    check(try imported.exportBackup() == beforeRendering, "Reading a detail must not mutate notebook or draft")
    var manuallyEdited = imported.book.words[0]; manuallyEdited.meaning = "我的个人笔记"
    let manualText = WordDetailPanel.contents(for: manuallyEdited).string
    check(manualText.contains("我的个人笔记") && manualText.contains(explanation.short_meaning),
          "Manual meaning and original AI meaning must both remain visible")
    let plainText = WordDetailPanel.contents(for: Word(text: "plain", meaning: "普通的")).string
    check(plainText.contains("普通的") && plainText.contains("还没有保存"), "Legacy words without AI must still open")

    // Force a real disk-write error before the atomic primary-file replacement.
    let failing = Store(folder: root.appendingPathComponent("write-failure"))
    try failing.save("exploit", meaning: "功绩")
    try failing.draft("exploit", "功绩")
    let beforeFailure = try Data(contentsOf: failing.file)
    let inMemoryBefore = failing.book.words
    try FileManager.default.removeItem(at: failing.backup)
    try FileManager.default.createDirectory(at: failing.backup, withIntermediateDirectories: false)
    do {
        try failing.saveAI("exploit", detail: detail)
        preconditionFailure("Simulated write failure must throw")
    } catch { }
    check(try Data(contentsOf: failing.file) == beforeFailure && failing.book.words == inMemoryBefore && failing.book.draftWord == "exploit",
          "Failed adoption must preserve the existing file, in-memory record and draft")
    try FileManager.default.removeItem(at: failing.backup)
    try failing.saveAI("exploit", detail: detail)
    check(failing.book.words[0].ai == detail && failing.book.words[0].meaning == explanation.short_meaning,
          "Adoption must be retryable after a write failure")
    let beforeCollision = try store.exportBackup()
    do {
        try store.saveAI("prey", detail: detail, editing: old.id)
        preconditionFailure("Rename into another existing word must be rejected")
    } catch { }
    check(try store.exportBackup() == beforeCollision, "A rejected edit must not corrupt either entry")
    let raceFolder = root.appendingPathComponent("stale-file")
    let first = Store(folder: raceFolder)
    try first.save("alpha", meaning: "首个词")
    let second = Store(folder: raceFolder)
    try first.save("beta", meaning: "另一个版本新加的词")
    let freshMain = try Data(contentsOf: first.file), freshBackup = try Data(contentsOf: first.backup)
    do { try second.save("gamma", meaning: "过期状态尝试写入"); preconditionFailure("Stale snapshot must not commit") } catch { }
    check(second.externalChangeDetected && second.book.words.count == 1, "Conflict preserves the stale in-memory record for recovery")
    check(try Data(contentsOf: first.file) == freshMain && Data(contentsOf: first.backup) == freshBackup,
          "Conflict must preserve newer main file and backup before any writes")
    let reopened = Store(folder: raceFolder)
    try reopened.save("delta", meaning: "重开后可以写入")
    check(reopened.book.words.count == 3, "Reloading latest notebook permits subsequent writes")
    let initiallyEmpty = Store(folder: root.appendingPathComponent("created-elsewhere"))
    let concurrent = Store(folder: initiallyEmpty.folder)
    try concurrent.save("one", meaning: "新文件")
    do { try initiallyEmpty.save("two", meaning: "旧空状态"); preconditionFailure("External new file must be preserved") } catch { }
    check(initiallyEmpty.externalChangeDetected && Store(folder: concurrent.folder).book.words.count == 1,
          "A file created after startup must not be overwritten")
    print("PASS: \(checks) notebook adoption/persistence/detail regression checks; isolated temporary stores only")
}
