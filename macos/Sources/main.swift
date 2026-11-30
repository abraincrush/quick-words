import AppKit
import SQLite3

struct Word: Codable, Equatable {
    var id = UUID()
    var text: String
    var meaning: String
    var created = Date()
    var updated = Date()
    var ai: SavedAI? = nil
}
struct Notebook: Codable {
    var version = 1
    var words: [Word] = []
    var draftWord = ""
    var draftMeaning = ""
    var draftEditing: UUID?
    var draftAI: SavedAI? = nil
}
enum NoteError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let text) = self { return text }; return nil }
}
enum StartupGuard {
    static func shouldBlock(preview: Bool, runningBundleIDs: [String]) -> Bool {
        !preview && runningBundleIDs.contains { ["local.cjf.quickwords", "app.quickwords.desktop"].contains($0) }
    }
}
final class Store {
    let folder: URL
    var file: URL { folder.appendingPathComponent("words.json") }
    var backup: URL { folder.appendingPathComponent("words.backup.json") }
    private(set) var book = Notebook()
    private(set) var writable = true
    private(set) var externalChangeDetected = false
    private var lastFileData: Data?
    var recoveryMessage: String?
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    init(folder: URL) {
        self.folder = folder
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            let standard = ISO8601DateFormatter()
            if let date = standard.date(from: value) { return date }
            standard.formatOptions.insert(.withFractionalSeconds)
            if let date = standard.date(from: value) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Expected an ISO 8601 timestamp"))
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: file.path) {
                do {
                    let data = try Data(contentsOf: file)
                    book = try decode(data); lastFileData = data
                }
                catch {
                    if let saved = try? decode(Data(contentsOf: backup)) {
                        let damaged = folder.appendingPathComponent("words-unreadable-\(Int(Date().timeIntervalSince1970)).json")
                        try FileManager.default.copyItem(at: file, to: damaged)
                        book = saved
                        let data = try encoder.encode(saved)
                        try data.write(to: file, options: .atomic); lastFileData = data
                        recoveryMessage = "已从上一次备份恢复；原文件已保留。"
                    } else { throw error }
                }
            }
        } catch {
            writable = false
            recoveryMessage = "无法读取词本，原文件未改动。请从菜单打开记录文件夹。"
        }
    }
    func decode(_ data: Data) throws -> Notebook {
        let value = try decoder.decode(Notebook.self, from: data)
        guard value.version == 1, value.words.count <= 100000,
              value.words.allSatisfy({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.text.count <= 200 && $0.meaning.count <= 5000 }),
              Set(value.words.map(\.id)).count == value.words.count else {
            throw NoteError.invalid("这不是可读取的单词本备份。")
        }
        return value
    }
    func commit(_ value: Notebook) throws {
        guard writable else { throw NoteError.invalid("记录文件暂时不可写，内容还未保存。") }
        let data = try encoder.encode(value)
        _ = try decode(data)
        let current = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        guard current == lastFileData else {
            externalChangeDetected = true
            throw NoteError.invalid("词本已被另一版本或程序修改，本次没有覆盖。请先复制当前未保存的输入，再退出并重新打开随手记词。")
        }
        if FileManager.default.fileExists(atPath: file.path) {
            try encoder.encode(book).write(to: backup, options: .atomic)
        }
        try data.write(to: file, options: .atomic)
        book = value; lastFileData = data
    }
    func draft(_ word: String, _ meaning: String, editing: UUID? = nil, ai: SavedAI? = nil) throws {
        if word == book.draftWord && meaning == book.draftMeaning && editing == book.draftEditing && ai == book.draftAI { return }
        var b = book; b.draftWord = word; b.draftMeaning = meaning; b.draftEditing = editing; b.draftAI = ai; try commit(b)
    }
    func key(_ word: String) -> String { word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    @discardableResult func save(_ text: String, meaning: String, editing: UUID? = nil, ai: SavedAI? = nil) throws -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let meaning = meaning.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw NoteError.invalid("先写一个单词或短语。") }
        guard text.count <= 200, meaning.count <= 5000 else { throw NoteError.invalid("单词最多200字，释义最多5000字。") }
        var b = book
        let duplicate = b.words.firstIndex { key($0.text) == key(text) }
        let index = editing.flatMap { id in b.words.firstIndex { $0.id == id } } ?? duplicate
        if let editing, let duplicate, b.words[duplicate].id != editing {
            throw NoteError.invalid("词本里已有这个词，请修改已有记录。")
        }
        if let i = index {
            if key(b.words[i].text) != key(text) { b.words[i].ai = nil }
            b.words[i].text = text
            if let ai { b.words[i].ai = ai }
            if !meaning.isEmpty || editing != nil { b.words[i].meaning = meaning }
            b.words[i].updated = Date()
        } else { b.words.append(Word(text: text, meaning: meaning, ai: ai)) }
        b.draftWord = ""; b.draftMeaning = ""; b.draftEditing = nil; b.draftAI = nil
        try commit(b)
        return index != nil
    }
    func remove(_ id: UUID) throws -> Word? {
        var b = book
        guard let i = b.words.firstIndex(where: { $0.id == id }) else { return nil }
        let word = b.words.remove(at: i); try commit(b); return word
    }
    @discardableResult func saveAI(_ text: String, detail: SavedAI, editing: UUID? = nil) throws -> Bool {
        guard !detail.explanation.short_meaning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NoteError.invalid("这份解释还没有完整释义，请重新解释后保存。")
        }
        // The brief meaning and full context are committed together, including for existing words.
        return try save(text, meaning: detail.explanation.short_meaning, editing: editing, ai: detail)
    }
    func restore(_ word: Word) throws {
        guard !book.words.contains(where: { key($0.text) == key(word.text) }) else {
            throw NoteError.invalid("已有同名单词，未覆盖现有记录。")
        }
        var b = book; b.words.append(word); try commit(b)
    }
    func importBackup(_ data: Data) throws -> Int {
        guard data.count <= 30_000_000 else { throw NoteError.invalid("备份文件太大。") }
        let incoming = try decode(data)
        var b = book; var added = 0
        var keys = Set(b.words.map { key($0.text) }); var ids = Set(b.words.map(\.id))
        for var word in incoming.words where !keys.contains(key(word.text)) {
            if ids.contains(word.id) { word.id = UUID() }
            b.words.append(word); keys.insert(key(word.text)); ids.insert(word.id); added += 1
        }
        try commit(b); return added
    }
    func exportBackup() throws -> Data { try encoder.encode(book) }
    func exportText() -> String {
        book.words.sorted { $0.updated > $1.updated }.map { "\($0.text)\t\($0.meaning.replacingOccurrences(of: "\n", with: "；"))" }.joined(separator: "\n")
    }
}

// Quick definitions use only the bundled dictionary. AI is explicitly invoked separately.
func wordKey(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
}
enum LookupPhase {
    case idle
    case loading(UUID, String)
    case ready(String, String)
    case missing(String)
    case failed
}
enum EnterAction {
    case lookup(UUID, String)
    case save(String)
    case none
}
struct LookupFlow {
    private(set) var phase = LookupPhase.idle
    mutating func reset() { phase = .idle }
    mutating func adopt(_ key: String, meaning: String) { phase = .ready(key, meaning) }
    mutating func enter(_ text: String) -> EnterAction {
        let key = wordKey(text)
        guard !key.isEmpty else { return .none }
        switch phase {
        case .ready(let query, let meaning) where query == key: return .save(meaning)
        case .loading(_, let query) where query == key: return .none
        case .missing(let query) where query == key: return .none
        default:
            let token = UUID(); phase = .loading(token, key); return .lookup(token, key)
        }
    }
    @discardableResult mutating func complete(_ token: UUID, key: String, meaning: String?, failed: Bool = false) -> Bool {
        guard case .loading(let current, let query) = phase, current == token, query == key else { return false }
        if failed { phase = .failed }
        else if let meaning, !meaning.isEmpty { phase = .ready(key, meaning) }
        else { phase = .missing(key) }
        return true
    }
}
enum BriefMeaning {
    static func containsChinese(_ text: String) -> Bool { text.range(of: "[\\p{Han}]", options: .regularExpression) != nil }
    static func make(_ raw: String, maxSenses: Int = 2) -> String {
        let lines = raw.replacingOccurrences(of: "\\n", with: "\n").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { containsChinese($0) }
        guard !lines.isEmpty else { return "" }
        // Prefer ordinary dictionary senses over specialist labels such as [医] or [计].
        var first = lines.first { !$0.hasPrefix("[") && !$0.hasPrefix("【") } ?? lines[0]
        first = first.replacingOccurrences(of: "^\\s*(?:(?:n|v|vi|vt|adj|adv|a|ad|prep|pron|conj|interj|int|num|pl|aux|abbr|art|det)\\.[ /&]*)+", with: "", options: .regularExpression)
        first = first.replacingOccurrences(of: "^\\s*(?:\\[[^\\]]*\\]|【[^】]*】)\\s*", with: "", options: .regularExpression)
        let senses = first.components(separatedBy: CharacterSet(charactersIn: ",，;；")).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && containsChinese($0) }
        guard let main = senses.first else { return first }
        if maxSenses > 1, senses.count > 1, main.count + senses[1].count <= 26 { return main + "；" + senses[1] }
        return main
    }
}
enum DictionaryError: Error { case unavailable }
struct LocalDictionary {
    let url: URL?
    func lookup(_ text: String) throws -> String? {
        guard let url else { throw DictionaryError.unavailable }
        let curatedURL = url.deletingLastPathComponent().appendingPathComponent("CommonMeanings.json")
        if let data = try? Data(contentsOf: curatedURL), let curated = try? JSONDecoder().decode([String: String].self, from: data), let meaning = curated[wordKey(text)], BriefMeaning.containsChinese(meaning) { return meaning }
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }; throw DictionaryError.unavailable
        }
        defer { sqlite3_close(db) }
        func query(_ sql: String) throws -> [String] {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw DictionaryError.unavailable }
            defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, wordKey(text), -1, transient)
            var result: [String] = []
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                if let value = sqlite3_column_text(statement, 0) { result.append(String(cString: value)) }
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw DictionaryError.unavailable }
            return result
        }
        let exact = try query("SELECT meaning FROM entries WHERE word = ? COLLATE NOCASE LIMIT 1").first
        if let value = exact {
            let grammaticalOnly = value.range(of: "^\\s*(?:[A-Za-z]+\\.\\s*)?[A-Za-z][A-Za-z' -]*的(?:过去式|过去分词|现在分词|第三人称单数|复数|比较级|最高级)[。\\s]*$", options: .regularExpression) != nil
            let brief = BriefMeaning.make(value, maxSenses: 1)
            if !brief.isEmpty && !grammaticalOnly { return brief }
        }
        for value in try query("SELECT e.meaning FROM forms f JOIN entries e ON e.word = f.lemma COLLATE NOCASE WHERE f.form = ? COLLATE NOCASE ORDER BY length(f.lemma), f.lemma LIMIT 8") {
            let brief = BriefMeaning.make(value, maxSenses: 1); if !brief.isEmpty { return brief }
        }
        return exact.map { BriefMeaning.make($0, maxSenses: 1) }.flatMap { $0.isEmpty ? nil : $0 }
    }
}
func lookupFlowTest() {
    var flow = LookupFlow()
    guard case .lookup(let first, let key) = flow.enter("arousal") else { fatalError("First Return must request a definition") }
    guard case .none = flow.enter("arousal") else { fatalError("Loading cannot save") }
    precondition(flow.complete(first, key: key, meaning: "唤醒；兴奋"))
    guard case .save(let meaning) = flow.enter("arousal") else { fatalError("Second Return must save") }
    precondition(meaning == "唤醒；兴奋")
    flow.reset()
    guard case .lookup(let stale, let oldKey) = flow.enter("arousal") else { fatalError() }
    flow.reset()
    guard case .lookup(let fresh, let freshKey) = flow.enter("paradox") else { fatalError() }
    precondition(!flow.complete(stale, key: oldKey, meaning: "旧结果"))
    precondition(flow.complete(fresh, key: freshKey, meaning: nil))
    guard case .none = flow.enter("paradox") else { fatalError("A missing entry cannot be saved") }
    flow.reset()
    guard case .none = flow.enter(" ") else { fatalError() }
    precondition(BriefMeaning.make("n. 悖论, 矛盾的人或事\\n[计] 反论") == "悖论；矛盾的人或事")
    print("PASS: first Return previews, loading Return ignored, second Return saves, edited text invalidates result, stale response ignored, unknown words not saved")
}

final class FloatPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
final class InputSurface: NSView {
    var saved = false
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 10
        layer?.borderWidth = 0.75
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = (saved ? NSColor.controlAccentColor.withAlphaComponent(0.65) : NSColor.separatorColor.withAlphaComponent(0.6)).cgColor
    }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    func acknowledgeSave() {
        saved = true; needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.saved = false; self?.needsDisplay = true }
    }
}
final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextFieldDelegate, NSSearchFieldDelegate, NSTableViewDelegate, NSTableViewDataSource {
    let store: Store
    let preview: Bool
    var panel: FloatPanel!
    var library: NSWindow!
    var statusItem: NSStatusItem!
    let surface = InputSurface()
    let word = NSTextField()
    let previewMeaning = NSTextField(labelWithString: "")
    var flow = LookupFlow()
    lazy var dictionary = LocalDictionary(url: Bundle.main.url(forResource: "EnglishChinese", withExtension: "sqlite"))
    let search = NSSearchField()
    let table = NSTableView()
    let scroll = NSScrollView()
    let deleteButton = NSButton()
    let undoButton = NSButton()
    let exportButton = NSButton()
    var entries: [Word] = []
    var editing: UUID?
    var retainedDraftMeaning = ""
    var legacyNoteToKeep = ""
    var deleted: Word?
    var errorShown = false
    var draftTimer: Timer?
    var positioning = false
    var aiTask: Task<Void, Never>?
    var aiToken = UUID()
    var aiWord = ""
    var aiSource = ""
    var aiContext = ""
    var aiSentence = ""
    var contextChoices: [ContextChoice] = []
    var pendingAI: SavedAI?
    var displayedAI: SavedAI?
    var lastReadingApp: NSRunningApplication?
    var workspaceObserver: NSObjectProtocol?
    var keyMonitor: Any?
    lazy var explanationPanel = ExplanationPanel()
    lazy var wordDetailPanel = WordDetailPanel()
    lazy var modelSettings = ModelSettings(folder: store.folder)
    lazy var modelSettingsPanel = ModelSettingsPanel(settings: modelSettings)

    init(preview: Bool) {
        self.preview = preview
        let folder = preview ? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("quick-words-preview") : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("随手记词")
        store = Store(folder: folder)
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        panel = FloatPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 42), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "随手记词"; panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false; panel.isFloatingPanel = true; panel.isReleasedWhenClosed = false
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true; panel.delegate = self
        surface.wantsLayer = true; panel.contentView = surface
        word.frame = NSRect(x: 13, y: 10, width: 194, height: 22)
        word.font = .systemFont(ofSize: 16); word.isBordered = false; word.isBezeled = false
        word.drawsBackground = false; word.focusRingType = .none; word.placeholderString = nil
        word.delegate = self; word.target = self; word.action = #selector(saveWord)
        word.setAccessibilityIdentifier("word-input"); word.setAccessibilityLabel("单词输入，第一次回车查释义，第二次回车保存")
        surface.addSubview(word)
        previewMeaning.font = .systemFont(ofSize: 13)
        previewMeaning.textColor = .secondaryLabelColor
        previewMeaning.maximumNumberOfLines = 2; previewMeaning.lineBreakMode = .byTruncatingTail
        previewMeaning.isHidden = true; previewMeaning.setAccessibilityIdentifier("translation-preview")
        surface.addSubview(previewMeaning)
        installMenus(); buildLibrary()
        word.stringValue = store.book.draftWord; retainedDraftMeaning = store.book.draftMeaning; editing = store.book.draftEditing
        pendingAI = store.book.draftAI
        installAI()
        placeInitially(); refreshList(); panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(word)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if let message = store.recoveryMessage { report(message) }
    }
    func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; return item
    }
    func installMenus() {
        let main = NSMenu(); let appItem = NSMenuItem(); let appMenu = NSMenu(title: "随手记词")
        appMenu.addItem(item("显示输入框", #selector(revealPanel)))
        appMenu.addItem(item("查看词本", #selector(openList), key: "l"))
        appMenu.addItem(item("结合当前页面解释", #selector(explainCurrentWord), key: "\r"))
        appMenu.addItem(item("模型与密钥…", #selector(configureAPIKey)))
        appMenu.addItem(item("允许识别当前窗口…", #selector(enableScreenRecognition)))
        appMenu.addItem(item("隐藏输入框", #selector(hidePanel), key: "h"))
        appMenu.addItem(.separator()); appMenu.addItem(item("退出随手记词", #selector(quit), key: "q"))
        appItem.submenu = appMenu; main.addItem(appItem)
        let editItem = NSMenuItem(); let edit = NSMenu(title: "编辑")
        for (name, action, key) in [("撤销", Selector(("undo:")), "z"), ("剪切", #selector(NSText.cut(_:)), "x"), ("复制", #selector(NSText.copy(_:)), "c"), ("粘贴", #selector(NSText.paste(_:)), "v"), ("全选", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(withTitle: name, action: action, keyEquivalent: key)
        }
        editItem.submenu = edit; main.addItem(editItem); NSApp.mainMenu = main
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.title = "词"; statusItem.button?.toolTip = "随手记词"
        let menu = NSMenu()
        for (title, action) in [("显示输入框", #selector(revealPanel)), ("隐藏输入框", #selector(hidePanel)), ("结合当前页面解释 ⌘↵", #selector(explainCurrentWord)), ("查看词本", #selector(openList)), ("查看所选词的语境解释", #selector(showSavedExplanation)), ("模型与密钥…", #selector(configureAPIKey)), ("允许识别当前窗口…", #selector(enableScreenRecognition)), ("导出文本…", #selector(exportText)), ("导出备份…", #selector(exportJSON)), ("导入备份…", #selector(importJSON)), ("打开记录文件夹", #selector(openFolder)), ("退出", #selector(quit))] {
            menu.addItem(item(title, action))
        }
        statusItem.menu = menu
    }
    func buildLibrary() {
        library = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 400), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        library.title = "词本"; library.isReleasedWhenClosed = false; library.minSize = NSSize(width: 280, height: 260)
        library.center()
        let content = library.contentView!
        search.frame = NSRect(x: 16, y: 354, width: 288, height: 28)
        search.placeholderString = nil; search.delegate = self; search.autoresizingMask = [.width, .minYMargin]
        search.setAccessibilityLabel("搜索单词"); content.addSubview(search)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("words")); column.width = 280
        table.addTableColumn(column); table.headerView = nil; table.rowHeight = 48
        table.delegate = self; table.dataSource = self; table.target = self
        table.action = #selector(showSavedExplanation); table.doubleAction = #selector(showSavedExplanation)
        table.backgroundColor = .clear; table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityIdentifier("saved-words")
        let wordMenu = NSMenu()
        wordMenu.addItem(item("查看完整释义", #selector(showSavedExplanation)))
        wordMenu.addItem(item("修改单词…", #selector(editSelected))); table.menu = wordMenu
        scroll.frame = NSRect(x: 12, y: 48, width: 296, height: 294)
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = false
        scroll.autoresizingMask = [.width, .height]; content.addSubview(scroll)
        for (button, title, action, frame) in [(deleteButton, "删除", #selector(deleteSelected), NSRect(x: 12, y: 12, width: 58, height: 26)), (undoButton, "撤销删除", #selector(undoDelete), NSRect(x: 76, y: 12, width: 84, height: 26)), (exportButton, "导出…", #selector(exportMenu), NSRect(x: 236, y: 12, width: 72, height: 26))] {
            button.title = title; button.target = self; button.action = action; button.bezelStyle = .rounded; button.font = .systemFont(ofSize: 12)
            button.frame = frame; content.addSubview(button)
        }
        exportButton.autoresizingMask = [.minXMargin]
    }
    func placeInitially() {
        guard let screen = NSScreen.main else { return }
        let f = screen.visibleFrame; let defaults = UserDefaults.standard
        var origin = NSPoint(x: f.maxX-244, y: f.minY+40)
        if !preview, defaults.object(forKey: "panelX") != nil {
            origin = NSPoint(x: defaults.double(forKey: "panelX"), y: defaults.double(forKey: "panelTop")-42)
        }
        positioning = true; panel.setFrameOrigin(origin); clampToScreen(); positioning = false
    }
    func clampToScreen() {
        let frame = panel.frame
        let screen = NSScreen.screens.max { a, b in
            let ia = a.visibleFrame.intersection(frame), ib = b.visibleFrame.intersection(frame)
            return (ia.isNull ? 0 : ia.width*ia.height) < (ib.isNull ? 0 : ib.width*ib.height)
        } ?? NSScreen.main
        guard let screen else { return }; let f = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: max(f.minX+6, min(frame.minX, f.maxX-frame.width-6)), y: max(f.minY+6, min(frame.minY, f.maxY-frame.height-6))))
    }
    @objc func screenChanged() { clampToScreen() }
    func windowDidMove(_ notification: Notification) {
        if !preview && !positioning {
            UserDefaults.standard.set(panel.frame.minX, forKey: "panelX"); UserDefaults.standard.set(panel.frame.maxY, forKey: "panelTop")
        }
    }
    func report(_ message: String) {
        guard !errorShown else { return }; errorShown = true
        let alert = NSAlert(); alert.messageText = message; alert.addButton(withTitle: "好")
        alert.window.level = .floating; alert.runModal(); errorShown = false
    }
    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSSearchField === search { refreshList(); return }
        invalidateAI()
        flow.reset(); retainedDraftMeaning = ""; legacyNoteToKeep = ""; renderLookup()
        draftTimer?.invalidate()
        draftTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in self?.flushDraft() }
    }
    @discardableResult func flushDraft() -> Bool {
        draftTimer?.invalidate(); draftTimer = nil
        // Report an external edit once; keep typed text available without a modal on every key.
        if store.externalChangeDetected { return false }
        do { try store.draft(word.stringValue, retainedDraftMeaning, editing: editing, ai: pendingAI); return true }
        catch { report(error.localizedDescription); return false }
    }
    @objc func saveWord() {
        guard NSApp.currentEvent?.isARepeat != true else { return }
        if NSApp.currentEvent?.modifierFlags.contains(.command) == true { explainCurrentWord(); return }
        let text = word.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.count <= 200 else { report("单词或短语最多200字。"); return }
        draftTimer?.invalidate()
        switch flow.enter(text) {
        case .none: return
        case .save(let meaning):
            do {
                let storedMeaning = legacyNoteToKeep.isEmpty ? meaning : meaning + "\n" + legacyNoteToKeep
                try store.save(text, meaning: storedMeaning, editing: editing, ai: pendingAI)
                finishSave()
            } catch { report(error.localizedDescription) }
        case .lookup(let token, let key):
            renderLookup(); flushDraft()
            // Reuse an existing personal note rather than replacing it with a dictionary sense.
            let existing = store.book.words.first { wordKey($0.text) == key && !$0.meaning.isEmpty }
            let oldMeaning = !retainedDraftMeaning.isEmpty ? retainedDraftMeaning : existing?.meaning
            let remembered = oldMeaning.flatMap { BriefMeaning.containsChinese($0) ? $0 : nil }
            legacyNoteToKeep = remembered == nil ? (oldMeaning ?? "") : ""
            let dictionary = self.dictionary
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result: Result<String?, Error> = Result { if let remembered { return remembered }; return try dictionary.lookup(key) }
                DispatchQueue.main.async {
                    guard let self, wordKey(self.word.stringValue) == key else { return }
                    let meaning: String?; let failed: Bool
                    switch result { case .success(let value): meaning = value; failed = false
                    case .failure: meaning = nil; failed = true }
                    guard self.flow.complete(token, key: key, meaning: meaning, failed: failed) else { return }
                    self.retainedDraftMeaning = meaning.map { self.legacyNoteToKeep.isEmpty ? $0 : $0 + "\n" + self.legacyNoteToKeep } ?? (oldMeaning ?? "")
                    self.renderLookup(); self.flushDraft()
                }
            }
        }
    }
    func finishSave() {
        draftTimer?.invalidate(); draftTimer = nil
        invalidateAI()
        editing = nil; retainedDraftMeaning = ""; legacyNoteToKeep = ""; word.stringValue = ""; flow.reset()
        renderLookup(); refreshList(); surface.acknowledgeSave(); panel.makeFirstResponder(word)
    }
    func renderLookup() {
        let text: String
        switch flow.phase {
        case .idle: text = ""
        case .loading: text = "…"
        case .ready(_, let meaning): text = BriefMeaning.make(meaning)
        case .missing: text = "未收录，请检查拼写"
        case .failed: text = "词库暂不可用，回车重试"
        }
        let measured = (text as NSString).boundingRect(with: NSSize(width: 194, height: 100), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: NSFont.systemFont(ofSize: 13)]).height
        let lineHeight = max(18, min(34, ceil(measured)))
        let height: CGFloat = text.isEmpty ? 42 : 46 + lineHeight
        let old = panel.frame; positioning = true
        panel.setFrame(NSRect(x: old.minX, y: old.maxY-height, width: 220, height: height), display: true)
        word.frame = NSRect(x: 13, y: height-32, width: 194, height: 22)
        previewMeaning.frame = NSRect(x: 13, y: 10, width: 194, height: lineHeight)
        previewMeaning.stringValue = text; previewMeaning.toolTip = text
        previewMeaning.isHidden = text.isEmpty
        clampToScreen(); positioning = false
    }
    @objc func hidePanel() { if flushDraft() { panel.orderOut(nil) } }
    @objc func revealPanel() { clampToScreen(); panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(word) }
    @objc func openList() { refreshList(); NSApp.activate(ignoringOtherApps: true); library.makeKeyAndOrderFront(nil) }
    func refreshList() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        entries = store.book.words.filter { query.isEmpty || $0.text.localizedCaseInsensitiveContains(query) || $0.meaning.localizedCaseInsensitiveContains(query) }.sorted { $0.updated > $1.updated }
        table.reloadData(); tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification))
        undoButton.isEnabled = deleted != nil
        library.title = "词本 · \(store.book.words.count)"
    }
    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: 280, height: 48))
        let label = NSTextField(labelWithString: entries[row].text)
        label.font = .systemFont(ofSize: 15); label.lineBreakMode = .byTruncatingTail
        label.frame = NSRect(x: 8, y: 25, width: 264, height: 20); label.autoresizingMask = [.width]
        let note = NSTextField(labelWithString: BriefMeaning.make(entries[row].meaning))
        note.font = .systemFont(ofSize: 12); note.textColor = .secondaryLabelColor
        note.frame = NSRect(x: 8, y: 5, width: 264, height: 18); note.autoresizingMask = [.width]; note.lineBreakMode = .byTruncatingTail
        cell.addSubview(label); cell.addSubview(note); cell.textField = label
        cell.toolTip = entries[row].text + "\n" + entries[row].meaning; return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) { deleteButton.isEnabled = entries.indices.contains(table.selectedRow) }
    @objc func editSelected() {
        let index = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard entries.indices.contains(index) else { return }
        let original = editing.flatMap { id in store.book.words.first { $0.id == id } }
        let changed = original.map { word.stringValue != $0.text || retainedDraftMeaning != $0.meaning } ?? (!word.stringValue.isEmpty || !retainedDraftMeaning.isEmpty)
        if changed { revealPanel(); report("先完成当前单词的确认保存，再修改其他记录。"); return }
        let entry = entries[index]
        invalidateAI(); pendingAI = entry.ai
        editing = entry.id; retainedDraftMeaning = entry.meaning; word.stringValue = entry.text
        flow.reset(); renderLookup(); flushDraft(); revealPanel(); word.selectText(nil)
    }
    @objc func deleteSelected() {
        guard entries.indices.contains(table.selectedRow) else { return }
        let id = entries[table.selectedRow].id
        // An in-progress rename remains a draft even if its previous record is deleted.
        do { deleted = try store.remove(id); if editing == id { editing = nil; flushDraft() }; refreshList() }
        catch { report(error.localizedDescription) }
    }
    @objc func undoDelete() {
        guard let deleted else { return }
        do { try store.restore(deleted); self.deleted = nil; refreshList() } catch { report(error.localizedDescription) }
    }
    @objc func exportMenu() {
        let menu = NSMenu(); menu.addItem(item("导出文本…", #selector(exportText))); menu.addItem(item("导出备份…", #selector(exportJSON)))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: exportButton.bounds.height), in: exportButton)
    }
    func exportFile(json: Bool) {
        flushDraft(); NSApp.activate(ignoringOtherApps: true)
        let dialog = NSSavePanel(); dialog.title = json ? "导出备份" : "导出单词"
        dialog.nameFieldStringValue = "随手记词-\(ISO8601DateFormatter().string(from: Date()).prefix(10)).\(json ? "json" : "txt")"
        dialog.level = .floating
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        do {
            let data = json ? try store.exportBackup() : Data(store.exportText().utf8)
            try data.write(to: url, options: .atomic)
        } catch { report("导出失败：\(error.localizedDescription)") }
    }
    @objc func exportJSON() { exportFile(json: true) }
    @objc func exportText() { exportFile(json: false) }
    @objc func importJSON() {
        NSApp.activate(ignoringOtherApps: true)
        let dialog = NSOpenPanel(); dialog.title = "导入备份（只添加新词）"; dialog.allowsMultipleSelection = false; dialog.canChooseDirectories = false; dialog.level = .floating
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        do {
            _ = try store.importBackup(Data(contentsOf: url))
            if let current = store.book.words.first(where: { wordKey($0.text) == wordKey(word.stringValue) && !$0.meaning.isEmpty }) { retainedDraftMeaning = current.meaning }
            legacyNoteToKeep = ""; flow.reset(); renderLookup(); flushDraft(); openList()
        }
        catch { report("导入失败，原记录未改变。") }
    }
    @objc func openFolder() { NSWorkspace.shared.open(store.folder) }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if flushDraft() { return .terminateNow }
        guard store.externalChangeDetected else { return .terminateCancel }
        if word.stringValue.isEmpty { return .terminateNow }
        let alert = NSAlert(); alert.messageText = "当前输入还没有保存"
        alert.informativeText = "词本已经由另一程序更新。请先复制输入框里的单词，再退出重开。选择直接退出会放弃这份尚未保存的输入，词本文件不会被覆盖。"
        alert.addButton(withTitle: "返回输入框"); alert.addButton(withTitle: "直接退出")
        if alert.runModal() == .alertSecondButtonReturn { return .terminateNow }
        revealPanel(); return .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) { if !store.externalChangeDetected { flushDraft() } }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { revealPanel(); return false }
}


func selfTest() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("quick-words-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let s = Store(folder: folder)
    try s.draft("arousal", "唤醒；兴奋")
    precondition(Store(folder: folder).book.draftMeaning == "唤醒；兴奋")
    try s.save("arousal", meaning: "唤醒；兴奋")
    try s.save("AROUSAL", meaning: "")
    precondition(s.book.words.count == 1 && s.book.words[0].meaning == "唤醒；兴奋")
    try s.save("arousal", meaning: "生理唤醒状态", editing: s.book.words[0].id)
    let item = try s.remove(s.book.words[0].id)!
    precondition(s.book.words.isEmpty); try s.restore(item)
    let exported = try s.exportBackup()
    let other = Store(folder: folder.appendingPathComponent("import"))
    let firstImport = try other.importBackup(exported); precondition(firstImport == 1)
    let secondImport = try other.importBackup(exported); precondition(secondImport == 0)
    precondition(other.book.words[0].meaning == "生理唤醒状态")
    let before = other.book.words
    do { _ = try other.importBackup(Data("broken".utf8)); preconditionFailure() } catch { }
    precondition(other.book.words == before)
    precondition(Store(folder: folder).book.words.map(\.text) == s.book.words.map(\.text))
    try s.save("paradox", meaning: "悖论")
    try Data("broken".utf8).write(to: s.file, options: .atomic)
    let recovered = Store(folder: folder)
    precondition(recovered.writable && recovered.recoveryMessage != nil && recovered.book.words.count == 1)
    let fixture = AIExplanation(short_meaning: "情境", scene_reconstruction: "孩子在模拟危险。", sentence_translation: "一种可能危险的情形。", native_intuition: "一套可能发生的情形", why_this_word: "突出所模拟的可能情形", usage_feel: "本句分析模拟活动", comparison: "", memory_hook: "", example_en: "", example_zh: "", uncertainty: "")
    let detail = SavedAI(explanation: fixture, context: "We discussed a possible scenario.", source: "Synthetic test", generatedAt: Date())
    let aiStore = Store(folder: folder.appendingPathComponent("ai-test"))
    try aiStore.draft("scenario", "情境", ai: detail)
    precondition(Store(folder: aiStore.folder).book.draftAI?.context == detail.context)
    try aiStore.save("scenario", meaning: "情境", ai: detail)
    precondition(Store(folder: aiStore.folder).book.words[0].ai?.explanation == fixture)
    try aiStore.save("scenario", meaning: "情形")
    precondition(aiStore.book.words[0].ai?.explanation == fixture)
    try aiStore.save("different", meaning: "不同的", editing: aiStore.book.words[0].id)
    precondition(aiStore.book.words[0].ai == nil && aiStore.book.draftAI == nil)
    let legacy = Data(#"{"version":1,"words":[],"draftWord":"old","draftMeaning":"旧草稿"}"#.utf8)
    let legacyBook = try aiStore.decode(legacy); precondition(legacyBook.draftAI == nil)
    print("PASS: storage/recovery; AI draft+detail round-trip; preserve duplicate detail; clear renamed context; legacy backup compatibility")
}
if CommandLine.arguments.contains("--self-test") {
    do { try selfTest(); lookupFlowTest() } catch { fputs("SELF TEST FAILED: \(error)\n", stderr); exit(1) }
} else if let flag = CommandLine.arguments.firstIndex(of: "--dictionary-test"), flag+1 < CommandLine.arguments.count {
    let dictionary = LocalDictionary(url: URL(fileURLWithPath: CommandLine.arguments[flag+1]))
    for word in ["scenario", "scenarios", "arousal", "unobtrusive", "paradox", "mammals", "inhabiting", "stumble", "emit", "apprehensive", "coping", "collectively", "went", "the", "zzqxxnotaword"] {
        do { print("\(word): \(try dictionary.lookup(word) ?? "NOT FOUND")") } catch { fputs("DICTIONARY ERROR: \(error)\n", stderr); exit(1) }
    }
} else {
    let application = NSApplication.shared
    let preview = CommandLine.arguments.contains("--preview")
    let otherBundles = NSWorkspace.shared.runningApplications.filter {
        $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
    }.compactMap(\.bundleIdentifier)
    // This runs before App/Store initialization and any notebook or draft access.
    if StartupGuard.shouldBlock(preview: preview, runningBundleIDs: otherBundles) {
        application.activate(ignoringOtherApps: true)
        let alert = NSAlert(); alert.messageText = "请先退出正在运行的随手记词"
        alert.informativeText = "旧版或另一实例仍在运行。为避免同时写入同一词本，请从它的菜单栏“词”中退出，然后再打开新版。本次启动没有读取或修改词本。"
        alert.addButton(withTitle: "好"); alert.runModal(); exit(0)
    }
    let delegate = App(preview: preview)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}
