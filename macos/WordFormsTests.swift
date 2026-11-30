// Standalone entry point. Do not include this file in the application build.
import Foundation
import CoreGraphics

@main struct WordFormsTests {
    static func main() throws {
        let dictionary = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "shared/EnglishChinese.sqlite")
        var passed = 0
        func check(_ value: @autoclosure () -> Bool, _ reason: String) {
            precondition(value(), reason); passed += 1
        }
        func matches(_ word: String, _ text: String) -> Bool {
            guard let pattern = WordForms.pattern(for: word, forms: WordForms.variants(for: word, dictionaryURL: dictionary)) else { return false }
            return pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        let exploit = WordForms.variants(for: "exploit", dictionaryURL: dictionary)
        check(Set(exploit) == Set(["exploit", "exploited", "exploiting", "exploits"]), "known exploit inflections only")
        check(Set(WordForms.variants(for: "exploiting", dictionaryURL: dictionary)) == Set(exploit), "inflected input resolves to same family")
        check(matches("exploit", "It works by exploiting a biological mechanism."), "base query matches present participle")
        check(matches("exploiting", "They exploit a biological mechanism."), "participle query matches base")
        check(!matches("exploit", "exploitation and exploitable resources"), "derivational words not included")
        check(!matches("arouse", "arousal") && !matches("arousal", "arousing"), "related different words not conflated")
        check(!matches("art", "partial artificial smart"), "boundaries retained for expanded forms")
        check(matches("art", "The arts are important."), "known noun plural accepted")
        check(matches("went", "We go home."), "irregular inflection accepted")
        check(!matches("explo", "They exploit the loophole."), "unknown prefixes not repaired speculatively")
        check(WordForms.variants(for: "seek out", dictionaryURL: dictionary) == ["seek out"], "phrases not changed one word at a time")
        check(WordForms.variants(for: "Exploit", dictionaryURL: nil) == ["exploit"], "dictionary unavailability safely falls back to exact")
        check(WordForms.pattern(for: "exploit", forms: ["a.*"])?.firstMatch(in: "arbitrary", range: NSRange(location: 0, length: 9)) == nil, "variants escaped as literals")

        let captured = ScreenText.choices(word: "exploit", text: "The tool works by exploiting an existing feature.", forms: exploit)
        check(captured.count == 1, "inflected word located in plain text")
        check(captured[0].sentence.contains("by exploiting an existing feature"), "selected sentence retained")
        let many = ScreenText.choices(word: "exploit", text: "They exploit a loophole. The tool works by exploiting an existing feature.", forms: exploit)
        check(many.count == 2, "base and inflected sentences remain separate candidates")
        let line = VisualOCRLine(text: "The tool works by exploiting an existing feature.", bounds: CGRect(x: 0.52, y: 0.7, width: 0.43, height: 0.02))
        let visual = try VisualContext.extract(word: "exploit", lines: [line], forms: exploit)
        check(visual.status == "matched" && visual.text.contains("exploiting"), "visual OCR matches same inflection set")
        let wrong = VisualOCRLine(text: "The exploitation can have serious consequences.", bounds: line.bounds)
        let rejected = try VisualContext.extract(word: "exploit", lines: [wrong], forms: exploit)
        check(rejected.status == "notFound", "visual OCR rejects derived noun")
        print("Passed \(passed) word-form and context integration tests. No browser or screen access.")
    }
}
