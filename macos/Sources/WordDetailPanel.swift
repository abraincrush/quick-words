import AppKit

private final class WordDetailContentView: NSView {
    var onLayout: (() -> Void)?
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// A notebook reader. Opening a saved word never changes the floating input or calls the API.
final class WordDetailPanel {
    private let window: NSWindow
    private let content = WordDetailContentView()
    private let scroll = NSScrollView()
    private let text = NSTextView()

    init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 680),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "词本 · 单词详解"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 400, height: 360)
        window.backgroundColor = .white
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = content
        window.center()
        window.setFrameAutosaveName("QuickWordsNotebookDetail")

        content.autoresizingMask = [.width, .height]
        content.onLayout = { [weak self] in self?.layoutContent() }
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .white

        text.isEditable = false
        text.isSelectable = true
        text.isRichText = true
        text.importsGraphics = false
        text.allowsUndo = false
        text.backgroundColor = .white
        text.drawsBackground = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.minSize = NSSize(width: 0, height: 0)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                             height: CGFloat.greatestFiniteMagnitude)
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: 0, height: 8)
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.lineFragmentPadding = 0
        text.setAccessibilityLabel("词本中已保存的单词、释义和语境详解")
        scroll.documentView = text
        content.addSubview(scroll)
        layoutContent()
    }

    private func layoutContent() {
        let margin: CGFloat = 28
        scroll.frame = NSRect(x: margin, y: 16,
                              width: max(1, content.bounds.width - margin * 2),
                              height: max(1, content.bounds.height - 32))
        let size = scroll.contentSize
        text.setFrameSize(NSSize(width: size.width, height: max(size.height, text.frame.height)))
        text.textContainer?.containerSize = NSSize(width: max(1, size.width),
                                                   height: CGFloat.greatestFiniteMagnitude)
    }

    func show(entry: Word) {
        window.title = "词本 · " + entry.text
        text.textStorage?.setAttributedString(Self.contents(for: entry))
        layoutContent()
        text.setSelectedRange(NSRange(location: 0, length: 0))
        text.scrollToBeginningOfDocument(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func dismiss() { window.orderOut(nil) }

    // Kept independent of window state so the saved content can be checked without editing a draft.
    static func contents(for entry: Word) -> NSAttributedString {
        let output = NSMutableAttributedString(string: "")
        func append(_ value: String, size: CGFloat = 15, weight: NSFont.Weight = .regular,
                    color: NSColor = .labelColor, spacing: CGFloat = 12) {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 5
            style.paragraphSpacing = spacing
            style.lineBreakMode = .byWordWrapping
            output.append(NSAttributedString(string: value + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: color,
                .paragraphStyle: style
            ]))
        }
        func section(_ heading: String, _ value: String) {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            append(heading, size: 12, weight: .medium, color: .secondaryLabelColor, spacing: 5)
            append(value, spacing: 22)
        }

        append(entry.text, size: 28, weight: .medium, spacing: 8)
        append(entry.meaning.isEmpty ? "尚未添加释义" : entry.meaning,
               size: 19, weight: .medium, spacing: 24)
        guard let saved = entry.ai else {
            append("还没有保存这个词的语境详解。", size: 13, color: .secondaryLabelColor)
            return output
        }

        let result = saved.explanation
        // Preserve a manually edited notebook meaning while retaining the AI's original interpretation.
        if result.short_meaning.trimmingCharacters(in: .whitespacesAndNewlines)
            != entry.meaning.trimmingCharacters(in: .whitespacesAndNewlines) {
            section("AI 本句释义", result.short_meaning)
        }
        section("词语本意", result.basic_meaning ?? "")
        section("先回到这句话里", result.scene_reconstruction)
        if let sentence = saved.sentence { section("原句", sentence) }
        section("原句译文", result.sentence_translation)
        section("这个词给人的感觉", result.native_intuition)
        section("为什么这里用它", result.why_this_word)
        section("怎样自然地用", result.usage_feel)
        section("换一个词会怎样", result.comparison)
        section("这样记", result.memory_hook)
        section("再看一个例句", [result.example_en, result.example_zh]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n"))
        section("需要留意", result.uncertainty)
        section("当时的上下文", saved.context)
        if !saved.source.isEmpty {
            append(saved.source, size: 12, color: .secondaryLabelColor, spacing: 6)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy 年 M 月 d 日 HH:mm"
        append("解释生成于 " + formatter.string(from: saved.generatedAt),
               size: 12, color: .secondaryLabelColor, spacing: 8)
        return output
    }
}
