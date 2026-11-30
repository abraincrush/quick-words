import Foundation
import SQLite3

/// Expands only inflections explicitly recorded in the bundled dictionary.
/// No stemming, prefix matching, derivational relatives, network, or dictionary writes.
enum WordForms {
    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func variants(for word: String, dictionaryURL: URL?) -> [String] {
        let query = normalized(word)
        guard !query.isEmpty else { return [] }
        // A multi-word expression stays exact; changing individual words could change its sense.
        guard query.count <= 100,
              query.range(of: "^[a-z]+(?:[-'][a-z]+)*$", options: .regularExpression) != nil,
              let url = dictionaryURL else { return [query] }
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            if let database { sqlite3_close(database) }; return [query]
        }
        defer { sqlite3_close(database) }
        func read(_ sql: String, parameter: String) -> [String] {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, parameter, -1, transient)
            var result: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW, result.count < 32 {
                if let raw = sqlite3_column_text(statement, 0) {
                    let form = normalized(String(cString: raw))
                    if form.count <= 100,
                       form.range(of: "^[a-z]+(?:[-'][a-z]+)*$", options: .regularExpression) != nil { result.append(form) }
                }
            }
            return result
        }
        let roots = Array(Set([query] + read("SELECT lemma FROM forms WHERE form = ? COLLATE NOCASE ORDER BY lemma LIMIT 8", parameter: query))).sorted()
        var values = Set([query])
        for root in roots {
            values.insert(root)
            for form in read("SELECT form FROM forms WHERE lemma = ? COLLATE NOCASE ORDER BY form LIMIT 32", parameter: root) { values.insert(form) }
        }
        return [query] + Array(values.subtracting([query]).sorted().prefix(31))
    }

    /// Shared Unicode word boundaries keep art away from partial, including expanded forms.
    static func pattern(for word: String, forms: [String] = []) -> NSRegularExpression? {
        let query = normalized(word)
        guard !query.isEmpty, query.count <= 200,
              query.range(of: "[a-z]", options: .regularExpression) != nil else { return nil }
        let variants = [query] + forms.prefix(32).map(normalized).filter { !$0.isEmpty && $0.count <= 200 }
        let escaped = Set(variants).sorted { $0.count > $1.count }.map { variant in
            variant.split(whereSeparator: \.isWhitespace)
                .map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+")
        }
        return try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_])(?:" + escaped.joined(separator: "|") + ")(?![\\p{L}\\p{N}_])", options: .caseInsensitive)
    }
}
