import AppKit
import CoreGraphics
import ScreenCaptureKit
import Vision

/// Only text leaves the local OCR step. No image, window title, or screenshot path is returned.
struct VisualSnippet: Sendable {
    let text: String
    let candidates: [String]
    /// matched, ambiguous, notFound, noText, or insufficientContext. Only matched has text.
    let status: String
}

enum VisualContextError: Error, LocalizedError {
    case permissionRequired
    case unsupportedSystem
    case invalidWord
    case noVisibleWindow
    case applicationChanged
    case captureFailed
    case recognitionFailed

    var errorDescription: String? {
        switch self {
        case .permissionRequired: return "macOS 尚未向当前版本开放录屏权限。若设置里已经开启，请先退出并重新打开随手记词；更新前的授权可能需要重新关联。"
        case .unsupportedSystem: return "当前页面识别需要 macOS 14 或更新版本。"
        case .invalidWord: return "请先输入需要查找的英文单词或短语。"
        case .noVisibleWindow: return "没有找到当前阅读应用的可见窗口。"
        case .applicationChanged: return "阅读窗口已切换，请回到目标页面后重试。"
        case .captureFailed: return "暂时无法识别这个窗口，请重试。"
        case .recognitionFailed: return "当前窗口的文字识别失败，请重试。"
        }
    }
}

/// Internal, also usable by synthetic extraction tests without taking screenshots.
struct VisualOCRLine: Sendable {
    let text: String
    /// Vision coordinates: normalized, origin at the bottom left.
    let bounds: CGRect
}

enum VisualContext {
    /// One user-triggered capture of one window. Does not request permission, create a stream,
    /// start an application, inspect background windows, write files, or use the network.
    /// The caller must supply the reading app's PID captured when its shortcut was invoked.
    @MainActor
    static func capture(word: String, applicationPID: pid_t, forms: [String] = []) async throws -> VisualSnippet {
        _ = try targetPattern(word, forms: forms)
        guard #available(macOS 14.0, *) else { throw VisualContextError.unsupportedSystem }
        guard CGPreflightScreenCaptureAccess() else { throw VisualContextError.permissionRequired }
        try Task.checkCancellation()
        try verifyForeground(applicationPID)
        let windowID = try frontWindowID(applicationPID)

        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) }
        catch {
            if !CGPreflightScreenCaptureAccess() { throw VisualContextError.permissionRequired }
            throw VisualContextError.captureFailed
        }
        try Task.checkCancellation()
        try verifyForeground(applicationPID)
        guard try frontWindowID(applicationPID) == windowID else { throw VisualContextError.applicationChanged }
        guard let window = content.windows.first(where: {
            $0.windowID == windowID && $0.owningApplication?.processID == applicationPID && $0.isOnScreen
        }) else { throw VisualContextError.noVisibleWindow }

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        // Preserve native aspect ratio, with a bounded pixel allocation for large monitors.
        let scale = max(1.0, Double(filter.pointPixelScale))
        let width = max(1.0, Double(filter.contentRect.width) * scale)
        let height = max(1.0, Double(filter.contentRect.height) * scale)
        let reduction = min(1.0, 4096.0 / max(width, height), sqrt(12_000_000.0 / (width * height)))
        configuration.width = max(1, Int((width * reduction).rounded()))
        configuration.height = max(1, Int((height * reduction).rounded()))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.captureResolution = .best

        let image: CGImage
        do { image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) }
        catch {
            if !CGPreflightScreenCaptureAccess() { throw VisualContextError.permissionRequired }
            throw VisualContextError.captureFailed
        }
        try Task.checkCancellation()
        try verifyForeground(applicationPID)
        guard try frontWindowID(applicationPID) == windowID else { throw VisualContextError.applicationChanged }
        // Image lifetime is bounded by this operation; no file or shared image cache is created.
        let lines = try await Task.detached(priority: .userInitiated) {
            try recognize(image)
        }.value
        try Task.checkCancellation()
        try verifyForeground(applicationPID)
        guard try frontWindowID(applicationPID) == windowID else { throw VisualContextError.applicationChanged }
        return try extract(word: word, lines: lines, forms: forms)
    }

    @MainActor
    private static func verifyForeground(_ pid: pid_t) throws {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated, !app.isHidden else {
            throw VisualContextError.noVisibleWindow
        }
        // Our own floating/AI panel may have become key after the shortcut. Any other app
        // taking the foreground invalidates this operation rather than sampling a stale app.
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard foreground == pid || foreground == ProcessInfo.processInfo.processIdentifier else {
            throw VisualContextError.applicationChanged
        }
    }

    private static func frontWindowID(_ pid: pid_t) throws -> CGWindowID {
        // CGWindowListCopyWindowInfo returns front-to-back order; never rely on SCK's array order.
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            throw VisualContextError.noVisibleWindow
        }
        for info in windows {
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0.01,
                  let raw = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: raw as CFDictionary), frame.width >= 160, frame.height >= 100,
                  let id = info[kCGWindowNumber as String] as? NSNumber else { continue }
            return CGWindowID(id.uint32Value)
        }
        throw VisualContextError.noVisibleWindow
    }

    private static func recognize(_ image: CGImage) throws -> [VisualOCRLine] {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US", "zh-Hans"]
        request.usesLanguageCorrection = false
        // Do not inject the queried word as a recognition hint; that can create false matches.
        do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([request]) }
        catch { throw VisualContextError.recognitionFailed }
        try Task.checkCancellation()
        return (request.results ?? []).compactMap { observation in
            guard let result = observation.topCandidates(1).first, result.confidence >= 0.4 else { return nil }
            let text = normalize(result.string)
            guard !text.isEmpty else { return nil }
            return VisualOCRLine(text: text, bounds: observation.boundingBox)
        }
    }

    private static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .replacingOccurrences(of: "[\\s]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func targetPattern(_ word: String, forms: [String] = []) throws -> NSRegularExpression {
        guard let pattern = WordForms.pattern(for: word, forms: forms) else { throw VisualContextError.invalidWord }
        return pattern
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func sameColumn(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = max(0, min(a.maxX, b.maxX) - max(a.minX, b.minX))
        return overlap >= min(a.width, b.width) * 0.55 && abs(a.minX - b.minX) <= max(0.075, max(a.width, b.width) * 0.22)
    }

    private static func joined(_ lines: [String], regex: NSRegularExpression) -> String {
        var text = ""
        for line in lines {
            if text.hasSuffix("-"), line.first?.isLetter == true {
                let tail = String(text.split(whereSeparator: { $0.isWhitespace }).last ?? "")
                let head = String(line.prefix(while: { $0.isLetter }))
                // Remove a wrap hyphen only when the joined word is the exact queried target.
                // Otherwise keep compound-word punctuation from the recognized source.
                if matches(regex, String(tail.dropLast()) + head) { text.removeLast() }
                text += line
            } else { text += (text.isEmpty ? "" : " ") + line }
        }
        return normalize(text)
    }

    /// Pure text/geometry processing, deliberately exposed internally for no-capture tests.
    static func extract(word: String, lines: [VisualOCRLine], forms: [String] = []) throws -> VisualSnippet {
        let regex = try targetPattern(word, forms: forms)
        // A URL/address-bar hit is not reading context.
        let ordered = lines.filter {
            !$0.text.contains("://") && $0.bounds.width > 0 && $0.bounds.height > 0
        }.map { VisualOCRLine(text: normalize($0.text), bounds: $0.bounds) }.sorted {
            if $0.bounds.midY != $1.bounds.midY { return $0.bounds.midY > $1.bounds.midY }
            return $0.bounds.minX < $1.bounds.minX
        }
        guard !ordered.isEmpty else { return VisualSnippet(text: "", candidates: [], status: "noText") }
        var hits = Set(ordered.indices.filter { matches(regex, ordered[$0].text) })
        // A phrase or hyphenated word may wrap over two adjacent OCR lines.
        for i in ordered.indices {
            let below = ordered.indices.filter {
                ordered[$0].bounds.midY < ordered[i].bounds.midY && sameColumn(ordered[i].bounds, ordered[$0].bounds)
            }.min { abs(ordered[$0].bounds.midY - ordered[i].bounds.midY) < abs(ordered[$1].bounds.midY - ordered[i].bounds.midY) }
            if let j = below,
               abs(ordered[j].bounds.midY - ordered[i].bounds.midY) <= max(ordered[i].bounds.height * 2.6, 0.035),
               !hits.contains(i), !hits.contains(j), matches(regex, joined([ordered[i].text, ordered[j].text], regex: regex)) {
                hits.insert(i); hits.insert(j)
            }
        }
        guard !hits.isEmpty else { return VisualSnippet(text: "", candidates: [], status: "notFound") }

        // Only nearby occurrences in the same column share a candidate; different paragraphs
        // or columns remain separate instead of guessing which sense the reader intended.
        var groups: [[Int]] = []
        for index in hits.sorted() {
            if let group = groups.firstIndex(where: { indices in indices.contains { other in
                sameColumn(ordered[index].bounds, ordered[other].bounds) &&
                abs(ordered[index].bounds.midY - ordered[other].bounds.midY) <= max(max(ordered[index].bounds.height, ordered[other].bounds.height) * 3.2, 0.035)
            } }) { groups[group].append(index) }
            else { groups.append([index]) }
        }

        var candidates: [String] = []
        for group in groups {
            let anchor = ordered[group[0]].bounds
            let column = ordered.indices.filter { sameColumn(anchor, ordered[$0].bounds) }
            let locations = group.compactMap { column.firstIndex(of: $0) }
            guard let first = locations.min(), let last = locations.max() else { continue }
            var included = Array(column[first...last])
            for direction in [-1, 1] {
                var cursor = direction < 0 ? first : last
                for _ in 0..<2 {
                    let next = cursor + direction
                    guard column.indices.contains(next) else { break }
                    let a = ordered[column[cursor]].bounds, b = ordered[column[next]].bounds
                    guard abs(a.midY-b.midY) <= max(max(a.height, b.height)*3.0, 0.045) else { break }
                    included.append(column[next]); cursor = next
                }
            }
            let paragraph = joined(included.sorted().map { ordered[$0].text }, regex: regex)
            guard matches(regex, paragraph) else { continue }
            var sentences: [String] = []
            paragraph.enumerateSubstrings(in: paragraph.startIndex..<paragraph.endIndex, options: .bySentences) { part, _, _, _ in
                if let part { sentences.append(normalize(part)) }
            }
            let matching = sentences.indices.filter { matches(regex, sentences[$0]) }
            let snippet: String
            if let first = matching.first, let last = matching.last {
                snippet = sentences[max(0, first-1)...min(sentences.count-1, last+1)].joined(separator: " ")
            } else { snippet = paragraph }
            let englishWords = snippet.components(separatedBy: CharacterSet.letters.inverted).filter { $0.range(of: "[A-Za-z]", options: .regularExpression) != nil }
            if englishWords.count >= 4 && snippet.count >= 18 { candidates.append(snippet) }
        }
        guard !candidates.isEmpty else { return VisualSnippet(text: "", candidates: [], status: "insufficientContext") }
        if candidates.count == 1 {
            return VisualSnippet(text: bounded(candidates[0], regex: regex, limit: 3000), candidates: [], status: "matched")
        }
        // Preserve ambiguity even if two visible occurrences happen to have identical text.
        candidates = Array(candidates.prefix(8))
        let budget = 3000 / candidates.count
        return VisualSnippet(text: "", candidates: candidates.map { bounded($0, regex: regex, limit: budget) }, status: "ambiguous")
    }

    private static func bounded(_ text: String, regex: NSRegularExpression, limit: Int) -> String {
        guard text.count > limit else { return text }
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range, in: text) else { return "" }
        let leading = max(0, (limit - text[range].count) / 2)
        let start = text.index(range.lowerBound, offsetBy: -leading, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(start, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
        return String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
