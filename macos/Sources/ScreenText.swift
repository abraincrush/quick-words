import Foundation

struct ContextChoice: Equatable {
    let excerpt: String
    let text: String
    let sentence: String
}

/// Plain-text processing only. It never opens browser tabs, HTML files, or the clipboard.
enum ScreenText {
    static func choices(word: String, text: String, forms: [String]) -> [ContextChoice] {
        guard let pattern = WordForms.pattern(for: word, forms: forms) else { return [] }
        var sentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { part, _, _, _ in
            if let part {
                let clean = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { sentences.append(clean) }
            }
        }
        if sentences.isEmpty { sentences = [text] }
        return sentences.compactMap { sentence in
            guard pattern.firstMatch(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)) != nil else { return nil }
            return ContextChoice(excerpt: String(sentence.prefix(200)), text: text, sentence: sentence)
        }
    }

    static func message(for status: String) -> String {
        switch status {
        case "ambiguous": return "画面中有几处相关文字，请选择正在阅读的那一句。"
        case "notFound": return "当前可见窗口没有识别到这个词。请将原句滚动到屏幕内后重新获取，也可以粘贴原句与前后文。"
        case "insufficientContext": return "只识别到单词或很短的片段。请让完整原句出现在屏幕内，或粘贴原句与前后文。"
        default: return "没有识别到足够文字。请重试，或粘贴原句与前后文。"
        }
    }
}
