// Standalone, no-capture tests. Do not compile this @main with the application main.swift.
// xcrun swiftc -target arm64-apple-macosx13.0 -lsqlite3 WordForms.swift VisualContext.swift VisualContextTests.swift -o /tmp/quickwords-visual-tests
// /tmp/quickwords-visual-tests
import Foundation
import CoreGraphics
@main struct VisualContextTests {
 static func line(_ text: String, _ y: CGFloat, _ x: CGFloat = 0.52) -> VisualOCRLine {
  VisualOCRLine(text: text, bounds: CGRect(x: x, y: y, width: 0.43, height: 0.02))
 }
 static func main() throws {
  let unique = try VisualContext.extract(word: "arousal", lines: [line("A scene unfolds in a cinema.", 0.8),line("They are in a state of high arousal.",0.77),line("Their heart rate is elevated.",0.74),line("这是左栏的教学内容。",0.77,0.02)])
  precondition(unique.status == "matched" && unique.text.contains("arousal") && !unique.text.contains("左栏") && unique.candidates.isEmpty)
  let separate = try VisualContext.extract(word: "arousal", lines:[line("Arousal is a bodily response.",0.8),line("A later account discusses arousal.",0.3)])
  precondition(separate.status == "ambiguous" && separate.text.isEmpty && separate.candidates.count == 2)
  let columns = try VisualContext.extract(word:"arousal", lines:[line("Arousal is a bodily response.",0.8),line("Arousal appears in the explanation.",0.8,0.02)])
  precondition(columns.status == "ambiguous" && columns.candidates.count == 2)
  let boundary = try VisualContext.extract(word:"art", lines:[line("The partial answer is insufficient.",0.8)])
  precondition(boundary.status == "notFound" && boundary.text.isEmpty)
  let phrase = try VisualContext.extract(word:"high arousal", lines:[line("They show high",0.8),line("arousal in the cinema.",0.77)])
  precondition(phrase.status == "matched" && phrase.text.contains("high arousal"))
  let wrapped = try VisualContext.extract(word:"unobtrusive",lines:[line("The design is unob-",0.8),line("trusive and easy to use.",0.77)])
  precondition(wrapped.status == "matched" && wrapped.text.contains("unobtrusive"))
  let compound = try VisualContext.extract(word:"well-being",lines:[line("Their well-",0.8),line("being matters to us.",0.77)])
  precondition(compound.status == "matched" && compound.text.contains("well-being"))
  let url = try VisualContext.extract(word:"arousal",lines:[line("file:///example/arousal.html",0.9)])
  precondition(url.text.isEmpty)
  let huge = String(repeating:"Unrelated text. ", count:300) + " The arousal matters. " + String(repeating:"More words. ",count:300)
  let bounded = try VisualContext.extract(word:"arousal",lines:[line(huge,0.8)])
  precondition(bounded.text.count <= 3000 && bounded.text.contains("arousal"))
  let empty = try VisualContext.extract(word:"arousal",lines:[])
  precondition(empty.status == "noText")
  let isolated = try VisualContext.extract(word:"scenario", lines:[line("scenario",0.8)])
  precondition(isolated.status == "insufficientContext" && isolated.text.isEmpty)
  print("PASS: unique context, column separation, dispersed ambiguity, word boundaries, phrase wrapping, target wrap hyphen, compound hyphen, URL exclusion, length bound, empty OCR. No screenshot was taken.")
 }
}
