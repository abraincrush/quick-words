import AppKit

struct AIExplanation: Codable, Equatable {
    let short_meaning: String
    let scene_reconstruction: String
    let sentence_translation: String
    let native_intuition: String
    let why_this_word: String
    let usage_feel: String
    let comparison: String
    let memory_hook: String
    let example_en: String
    let example_zh: String
    let uncertainty: String
    // Optional so previously saved explanations remain readable without migration.
    var basic_meaning: String? = nil
}

private final class ExplanationContentView: NSView {
    var onLayout: (() -> Void)?
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        onLayout?()
    }
}

final class ExplanationPanel: NSObject, NSTextViewDelegate {
    var onRequest: ((String) -> Void)?
    var onRecapture: (() -> Void)?
    var onUse: ((AIExplanation) -> Void)?
    var onCandidate: ((Int) -> Void)?
    var onContextEdited: (() -> Void)?

    private let window: NSWindow
    private let content = ExplanationContentView()
    private let wordLabel = NSTextField(labelWithString: "")
    private let sourceLabel = NSTextField(labelWithString: "")
    private let contextLabel = NSTextField(labelWithString: "原句与上下文")
    private let contextScroll = NSScrollView()
    private let contextText = NSTextView()
    private let candidatePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let resultScroll = NSScrollView()
    private let resultText = NSTextView()
    private let requestButton = NSButton(title: "重新解释", target: nil, action: nil)
    private let useButton = NSButton(title: "采用并保存", target: nil, action: nil)
    private var currentWord = ""
    private var candidateStrings: [String] = []
    private var result: AIExplanation?
    private var programmaticEdit = false

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 700),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "语境解释"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 460, height: 560)
        window.backgroundColor = .white
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = content
        window.center()
        content.autoresizingMask = [.width, .height]
        content.onLayout = { [weak self] in self?.layoutContent() }

        wordLabel.font = .systemFont(ofSize: 26, weight: .medium)
        wordLabel.lineBreakMode = .byTruncatingTail
        sourceLabel.font = .systemFont(ofSize: 11.5)
        sourceLabel.textColor = .secondaryLabelColor
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        contextLabel.font = .systemFont(ofSize: 12, weight: .medium)
        contextLabel.textColor = .secondaryLabelColor

        configureTextView(contextText, in: contextScroll, editable: true, fontSize: 13)
        contextText.delegate = self
        contextText.setAccessibilityLabel("原句与上下文，可编辑后重新解释")
        contextScroll.borderType = .lineBorder
        configureTextView(resultText, in: resultScroll, editable: false, fontSize: 15)
        resultText.setAccessibilityLabel("单词的语境解释")
        resultScroll.borderType = .noBorder

        candidatePopup.isHidden = true
        candidatePopup.menu?.autoenablesItems = false
        candidatePopup.font = .systemFont(ofSize: 12)
        candidatePopup.target = self
        candidatePopup.action = #selector(candidateChanged)
        candidatePopup.setAccessibilityLabel("选择目标词所在的句子")
        requestButton.target = self
        requestButton.action = #selector(requestExplanation)
        requestButton.bezelStyle = .rounded
        requestButton.keyEquivalent = "r"
        requestButton.keyEquivalentModifierMask = [.command]
        useButton.target = self
        useButton.action = #selector(useExplanation)
        useButton.bezelStyle = .rounded
        useButton.isEnabled = false
        for view in [wordLabel, sourceLabel, contextLabel, contextScroll, candidatePopup,
                     resultScroll, requestButton, useButton] {
            content.addSubview(view)
        }
        layoutContent()
    }

    private func configureTextView(_ text: NSTextView, in scroll: NSScrollView,
                                   editable: Bool, fontSize: CGFloat) {
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .white
        text.isEditable = editable
        text.isSelectable = true
        text.isRichText = false
        text.importsGraphics = false
        text.allowsUndo = editable
        text.font = .systemFont(ofSize: fontSize)
        text.textColor = .labelColor
        text.backgroundColor = .white
        text.drawsBackground = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.minSize = NSSize(width: 0, height: 0)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                              height: CGFloat.greatestFiniteMagnitude)
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: editable ? 9 : 0, height: 8)
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.lineFragmentPadding = editable ? 3 : 0
        scroll.documentView = text
    }

    private func layoutContent() {
        let width = content.bounds.width
        let height = content.bounds.height
        let margin: CGFloat = 24
        let available = max(200, width - margin * 2)
        wordLabel.frame = NSRect(x: margin, y: 18, width: available, height: 36)
        sourceLabel.frame = NSRect(x: margin, y: 59, width: available, height: 18)
        contextLabel.frame = NSRect(x: margin, y: 89, width: available, height: 18)
        contextScroll.frame = NSRect(x: margin, y: 114, width: available, height: 96)
        var bodyTop: CGFloat = 224
        if !candidatePopup.isHidden {
            candidatePopup.frame = NSRect(x: margin - 3, y: 218, width: available + 6, height: 26)
            bodyTop = 254
        }
        let buttonY = height - 51
        resultScroll.frame = NSRect(x: margin, y: bodyTop, width: available,
                                   height: max(100, buttonY - bodyTop - 16))
        requestButton.frame = NSRect(x: margin - 5, y: buttonY, width: 105, height: 32)
        useButton.frame = NSRect(x: width - margin - 132, y: buttonY, width: 137, height: 32)
        for (text, scroll) in [(contextText, contextScroll), (resultText, resultScroll)] {
            let contentWidth = scroll.contentSize.width
            text.setFrameSize(NSSize(width: contentWidth, height: max(scroll.contentSize.height, text.frame.height)))
            text.textContainer?.containerSize = NSSize(
                width: max(1, contentWidth - 2 * text.textContainerInset.width),
                height: CGFloat.greatestFiniteMagnitude)
        }
    }

    func show(word: String) {
        if currentWord != word {
            currentWord = word
            wordLabel.stringValue = word
            wordLabel.toolTip = word
            result = nil
            useButton.isEnabled = false
            programmaticEdit = true
            contextText.string = ""
            programmaticEdit = false
            sourceLabel.stringValue = ""
            candidatePopup.removeAllItems()
            candidateStrings = []
            candidatePopup.isHidden = true
            setMessage("正在准备原句与上下文…")
            setControlsLoading(false)
            layoutContent()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func dismiss() { window.orderOut(nil) }

    func setContext(text: String, source: String, candidates: [String]) {
        if contextText.string != text {
            result = nil
            useButton.isEnabled = false
        }
        programmaticEdit = true
        contextText.string = text
        contextText.scrollToBeginningOfDocument(nil)
        programmaticEdit = false
        sourceLabel.stringValue = source
        sourceLabel.toolTip = source
        let previousIndex = candidateStrings == candidates ? candidatePopup.indexOfSelectedItem : 0
        candidateStrings = candidates
        candidatePopup.removeAllItems()
        candidatePopup.addItem(withTitle: "选择正在读的句子…")
        candidatePopup.lastItem?.isEnabled = false
        for (index, candidate) in candidates.enumerated() {
            let singleLine = candidate.components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }.joined(separator: " ")
            let preview = singleLine.count > 110 ? String(singleLine.prefix(107)) + "…" : singleLine
            candidatePopup.addItem(withTitle: "\(index + 1). \(preview)")
            candidatePopup.lastItem?.toolTip = candidate
        }
        candidatePopup.selectItem(at: (0...candidates.count).contains(previousIndex) ? previousIndex : 0)
        candidatePopup.isHidden = candidates.isEmpty
        layoutContent()
    }

    func setLoading(_ message: String = "正在结合原句解释…") {
        result = nil
        useButton.isEnabled = false
        setControlsLoading(true)
        setMessage(message)
    }

    func show(result: AIExplanation) {
        self.result = result
        setControlsLoading(false)
        useButton.isEnabled = !result.short_meaning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let output = NSMutableAttributedString(string: "")
        let sections: [(String, String)] = [
            ("这里的意思", result.short_meaning),
            ("词语本意", result.basic_meaning ?? ""),
            ("先回到这句话里", result.scene_reconstruction),
            ("原句译文", result.sentence_translation),
            ("这个词给人的感觉", result.native_intuition),
            ("为什么这里用它", result.why_this_word),
            ("怎样自然地用", result.usage_feel),
            ("换一个词会怎样", result.comparison),
            ("这样记", result.memory_hook),
            ("再看一个例句", [result.example_en, result.example_zh].filter { !$0.isEmpty }.joined(separator: "\n")),
            ("还不能确定的地方", result.uncertainty)
        ]
        let headingStyle = NSMutableParagraphStyle()
        headingStyle.paragraphSpacingBefore = 16
        headingStyle.paragraphSpacing = 6
        let bodyStyle = NSMutableParagraphStyle()
        bodyStyle.lineSpacing = 5
        bodyStyle.paragraphSpacing = 3
        for (title, value) in sections where !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            output.append(NSAttributedString(string: title + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: headingStyle
            ]))
            output.append(NSAttributedString(string: value + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: title == "这里的意思" ? 18 : 15,
                                         weight: title == "这里的意思" ? .medium : .regular),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: bodyStyle
            ]))
        }
        resultText.textStorage?.setAttributedString(output)
        resultText.setSelectedRange(NSRange(location: 0, length: 0))
        resultText.scrollRangeToVisible(NSRange(location: 0, length: 0))
        resultScroll.contentView.scroll(to: .zero); resultScroll.reflectScrolledClipView(resultScroll.contentView)
        resultText.scrollToBeginningOfDocument(nil)
    }

    func showError(_ text: String) {
        result = nil
        useButton.isEnabled = false
        setControlsLoading(false)
        setMessage(text)
    }

    private func setMessage(_ message: String) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        resultText.textStorage?.setAttributedString(NSAttributedString(string: message, attributes: [
            .font: NSFont.systemFont(ofSize: 14),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: style
        ]))
        resultText.scrollToBeginningOfDocument(nil)
    }

    private func setControlsLoading(_ loading: Bool) {
        requestButton.title = contextText.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && candidateStrings.isEmpty ? "重新获取上下文" : "重新解释"
        requestButton.isEnabled = !loading
        candidatePopup.isEnabled = !loading
        contextText.isEditable = !loading
    }

    func textDidChange(_ notification: Notification) {
        guard !programmaticEdit, notification.object as? NSTextView === contextText else { return }
        onContextEdited?()
        if result != nil {
            result = nil
            useButton.isEnabled = false
            setMessage("上下文已修改，点“重新解释”查看这段文字中的用法。")
        }
    }

    @objc private func requestExplanation() {
        if contextText.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && candidateStrings.isEmpty {
            onRecapture?(); return
        }
        onRequest?(contextText.string)
    }

    @objc private func useExplanation() {
        guard let result, useButton.isEnabled else { return }
        onUse?(result)
    }

    @objc private func candidateChanged() {
        let index = candidatePopup.indexOfSelectedItem - 1
        guard candidateStrings.indices.contains(index) else { return }
        result = nil
        useButton.isEnabled = false
        onCandidate?(index)
    }
}
