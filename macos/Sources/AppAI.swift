import AppKit
import CoreGraphics

extension App {
    func installAI() {
        if let foreground = NSWorkspace.shared.frontmostApplication,
           foreground.processIdentifier != ProcessInfo.processInfo.processIdentifier { lastReadingApp = foreground }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            self?.lastReadingApp = app
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel, event.keyCode == 36,
                  event.modifierFlags.contains(.command) else { return event }
            if !event.isARepeat { self.explainCurrentWord() }
            return nil
        }
        explanationPanel.onRequest = { [weak self] context in self?.requestExplanation(context: context) }
        explanationPanel.onRecapture = { [weak self] in self?.explainCurrentWord() }
        explanationPanel.onContextEdited = { [weak self] in self?.discardPendingAI() }
        explanationPanel.onCandidate = { [weak self] index in self?.chooseContext(index) }
        explanationPanel.onUse = { [weak self] result in
            self?.adoptDisplayedExplanation(result)
        }
    }

    func adoptDisplayedExplanation(_ result: AIExplanation) {
        guard wordKey(word.stringValue) == wordKey(aiWord), !aiWord.isEmpty,
              let saved = displayedAI, saved.explanation == result else { return }
        do {
            try store.saveAI(word.stringValue, detail: saved, editing: editing)
            explanationPanel.dismiss()
            finishSave()
            revealPanel()
        } catch {
            // Leave the result and input available so a failed write can be retried.
            report(error.localizedDescription)
        }
    }

    func discardPendingAI() {
        guard pendingAI != nil else { return }
        pendingAI = nil; retainedDraftMeaning = ""; legacyNoteToKeep = ""
        flow.reset(); renderLookup(); flushDraft()
    }

    func invalidateAI() {
        aiTask?.cancel(); aiTask = nil; aiToken = UUID()
        pendingAI = nil; displayedAI = nil
        if !aiWord.isEmpty { explanationPanel.showError("输入的单词已改变。回到阅读页面，在输入框按 ⌘ 回车重新获取上下文。") }
        aiWord = ""; aiContext = ""; aiSentence = ""; contextChoices = []
    }

    @objc func explainCurrentWord() {
        let query = word.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 200 else { return }
        discardPendingAI()
        aiTask?.cancel(); aiToken = UUID(); let token = aiToken
        aiWord = query; displayedAI = nil; aiContext = ""; aiSentence = ""; contextChoices = []
        let foreground = NSWorkspace.shared.frontmostApplication
        let reader = foreground?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? lastReadingApp : foreground
        let readerPID = reader?.processIdentifier
        let appName = reader?.localizedName ?? "当前页面"
        let forms = WordForms.variants(for: query, dictionaryURL: dictionary.url)
        aiSource = "屏幕识别 · " + appName
        explanationPanel.show(word: query)
        explanationPanel.setContext(text: "", source: aiSource, candidates: [])
        explanationPanel.setLoading("正在从阅读窗口提取原句…")
        recordCaptureStatus(visual: "starting")
        aiTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let pid = readerPID else { throw VisualContextError.noVisibleWindow }
                let visual = try await VisualContext.capture(word: query, applicationPID: pid, forms: forms)
                guard self.aiToken == token, !Task.isCancelled, wordKey(self.word.stringValue) == wordKey(query) else { return }
                self.recordCaptureStatus(visual: visual.status)
                switch visual.status {
                case "matched":
                    self.aiContext = visual.text
                    self.explanationPanel.setContext(text: visual.text, source: self.aiSource, candidates: [])
                    self.requestExplanation(context: visual.text)
                case "ambiguous":
                    self.contextChoices = visual.candidates.flatMap { text in
                        ScreenText.choices(word: query, text: text, forms: forms)
                    }
                    self.explanationPanel.setContext(text: "", source: self.aiSource, candidates: self.contextChoices.map(\.excerpt))
                    self.explanationPanel.showError(ScreenText.message(for: visual.status))
                default:
                    self.explanationPanel.showError(ScreenText.message(for: visual.status))
                }
            } catch is CancellationError { return }
            catch {
                guard self.aiToken == token, !Task.isCancelled else { return }
                self.recordCaptureStatus(visual: "unavailable")
                self.explanationPanel.showError(error.localizedDescription + " 可在上方粘贴原句与前后文。")
            }
        }
    }

    func chooseContext(_ index: Int) {
        guard contextChoices.indices.contains(index) else { return }
        let choice = contextChoices[index]
        aiContext = choice.text; aiSentence = choice.sentence
        explanationPanel.setContext(text: choice.text, source: aiSource, candidates: contextChoices.map(\.excerpt))
        requestExplanation(context: choice.text)
    }

    func requestExplanation(context: String) {
        let context = context.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !aiWord.isEmpty, wordKey(aiWord) == wordKey(word.stringValue) else {
            explanationPanel.showError("输入的单词已改变，请在输入框按 ⌘ 回车重试。"); return
        }
        guard !context.isEmpty else {
            explanationPanel.showError(contextChoices.isEmpty ? "没有取得可靠上下文。请把目标原句和前后文粘贴到上方，再点“重新解释”。屏幕识别可在菜单栏“词 → 允许识别当前窗口”中开启。" : "这个词出现了多次，请从上方列表选择你正在读的句子。"); return
        }
        guard context.count <= 3500 else { explanationPanel.showError("上下文太长，请保留原句和相邻段落（最多 3500 字符）。"); return }
        discardPendingAI()
        // Editing the source removes the old target sentence so it cannot override the new context.
        if context != aiContext { aiSentence = ""; contextChoices = []; aiSource = "手动补充的上下文" }
        aiContext = context
        if aiSentence.isEmpty {
            let choices = ScreenText.choices(word: aiWord, text: context, forms: WordForms.variants(for: aiWord, dictionaryURL: dictionary.url))
            if choices.count == 1 { aiSentence = choices[0].sentence }
            else if choices.count > 1 {
                contextChoices = choices
                explanationPanel.setContext(text: context, source: aiSource, candidates: choices.map(\.excerpt))
                explanationPanel.showError("这段上下文有多个含目标词的句子，请选择具体的一句。"); return
            } else {
                explanationPanel.showError("上下文中没有找到目标词或已收录的词形，请检查识别结果，也可以粘贴正确的原句。"); return
            }
        }
        let provider: ModelConfig
        do { provider = try modelSettings.load() }
        catch { explanationPanel.showError(error.localizedDescription); return }
        aiTask?.cancel(); aiToken = UUID(); let token = aiToken
        let query = aiWord, source = aiSource, sentence = aiSentence
        displayedAI = nil
        explanationPanel.setContext(text: context, source: source, candidates: contextChoices.map(\.excerpt))
        explanationPanel.setLoading()
        aiTask = Task { @MainActor [weak self] in
            do {
                let result = try await DeepSeekClient.explain(word: query, context: context, title: source, selectedSentence: sentence, configuration: provider)
                guard let self, self.aiToken == token, !Task.isCancelled, wordKey(self.word.stringValue) == wordKey(query) else { return }
                self.displayedAI = SavedAI(explanation: result, context: context, source: source, generatedAt: Date(), sentence: sentence)
                self.explanationPanel.show(result: result)
            } catch {
                guard let self, self.aiToken == token, !Task.isCancelled else { return }
                self.explanationPanel.showError(error.localizedDescription)
            }
        }
    }

    @objc func showSavedExplanation() {
        let index = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard entries.indices.contains(index) else { return }
        wordDetailPanel.show(entry: entries[index])
    }

    @objc func configureAPIKey() { modelSettingsPanel.show() }

    @objc func enableScreenRecognition() {
        if CGPreflightScreenCaptureAccess() { report("屏幕识别已允许。回到阅读页面，输入单词后按 ⌘ 回车。"); return }
        _ = CGRequestScreenCaptureAccess()
        if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(settings) }
    }

    // No words, application identity, page text, URLs, images, or credentials in diagnostics.
    func recordCaptureStatus(visual: String) {
        let status: [String: Any] = ["time": ISO8601DateFormatter().string(from: Date()),
            "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            "screen_permission": CGPreflightScreenCaptureAccess(), "visual_status": visual]
        if let data = try? JSONSerialization.data(withJSONObject: status, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: store.folder.appendingPathComponent("capture-status.json"), options: .atomic)
        }
    }
}
