using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using Tesseract;

namespace QuickWords;

internal static class SelfTests
{
    public static void Run()
    {
        var root = Path.Combine(Path.GetTempPath(), "quick-words-tests-" + Guid.NewGuid().ToString("N"));
        var count = 0;
        void Check(bool condition, string message) { if (!condition) throw new Exception(message); count++; }
        try
        {
            var store = new NotebookStore(root);
            store.Save("exploit", "功绩"); var id = store.Book.Words[0].Id;
            var explanation = new Explanation { ShortMeaning = "利用", BasicMeaning = "exploit\nv. 利用；剥削。\nn. 功绩。", Intuition = "利用已有的条件。", Why = "借助原有机制。" };
            var detail = new SavedAI(explanation, "Horror exploits an evolved fear system.", "测试", DateTimeOffset.UtcNow, "Horror exploits an evolved fear system.");
            store.Draft("exploit", "功绩"); store.Save("EXPLOIT", explanation.ShortMeaning, detail);
            Check(store.Book.Words.Count == 1 && store.Book.Words[0].Id == id && store.Book.Words[0].Meaning == "利用", "Existing record must update without duplicates");
            Check(store.Book.DraftWord.Length == 0 && store.Book.Words[0].Ai?.Explanation.BasicMeaning == explanation.BasicMeaning, "Adoption must save full detail and clear draft");
            var restart = new NotebookStore(root); Check(restart.Book.Words[0].Ai?.Context == detail.Context, "Detail must survive restart");
            restart.Save("exploit", "利用"); Check(restart.Book.Words[0].Ai != null, "Offline later save must preserve AI detail");
            var removed = restart.Remove(id); restart.Restore(removed); Check(restart.Book.Words.Count == 1, "Delete undo must restore entry");
            var imported = new NotebookStore(Path.Combine(root, "import")); Check(imported.Import(restart.Export()) == 1 && imported.Import(restart.Export()) == 0, "Import deduplication");
            var bytes = imported.Export();
            try { imported.Import(Encoding.UTF8.GetBytes("{broken")); throw new Exception("Invalid import accepted"); } catch (JsonException) { }
            Check(bytes.SequenceEqual(imported.Export()), "Invalid import must preserve original file");
            var json = Encoding.UTF8.GetString(bytes); Check(!json.Contains("api_key") && json.Contains("basic_meaning"), "Backup should contain explanations, no API configuration");
            Check(System.Text.RegularExpressions.Regex.IsMatch(json, @"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ"), "Dates must be compatible with Mac ISO8601 format");
            var legacy = JsonSerializer.Deserialize<Explanation>("{\"short_meaning\":\"旧释义\",\"native_intuition\":\"旧解释\"}", JsonFiles.Options)!;
            Check(legacy.BasicMeaning == null && legacy.Intuition == "旧解释", "Legacy AI records must remain readable");
            var a = new ApiConfig("https://example.com/v1", "model-a"); var b = new ApiConfig("https://different.example/v1", "model-a");
            Check(a.CredentialTarget != b.CredentialTarget && a.CredentialTarget == (a with { Model = "model-b" }).CredentialTarget, "Credentials must be isolated by service endpoint");
            try { new ApiConfig("http://example.com", "x").Validate(); throw new Exception("Unsafe endpoint accepted"); } catch (ArgumentException) { }
            try { new ApiConfig("https://example.com/v1/chat/completions", "x").Validate(); throw new Exception("Full completion URL accepted"); } catch (ArgumentException) { }
            var badSettings = Path.Combine(root, "bad-settings"); Directory.CreateDirectory(badSettings); File.WriteAllText(Path.Combine(badSettings, "settings.json"), "broken");
            var recoveredSettings = new SettingsStore(badSettings);
            Check(recoveredSettings.Current.BaseUrl == "https://api.deepseek.com" && recoveredSettings.RecoveryMessage != null && Directory.GetFiles(badSettings, "*.unreadable-*").Length == 1, "Corrupt settings must preserve original and recover offline operation");
            var primaryBefore = File.ReadAllBytes(imported.FilePath); var backupPath = Path.Combine(imported.Folder, "words.backup.json");
            File.Delete(backupPath); Directory.CreateDirectory(backupPath);
            try { imported.Save("exploit", "应当无法写入"); throw new Exception("Blocked write unexpectedly succeeded"); } catch (IOException) { } catch (UnauthorizedAccessException) { }
            Check(primaryBefore.SequenceEqual(File.ReadAllBytes(imported.FilePath)) && imported.Book.Words[0].Meaning == "利用", "Failed write must not alter primary file or memory"); Directory.Delete(backupPath);
            var lines = new[] { new OcrLine("Horror works by exploiting an ancient fear system.", .55f, .3f, .4f, .03f), new OcrLine("We use our imagination to enter virtual worlds.", .55f, .34f, .4f, .03f), new OcrLine("Unrelated private notes in a separate column.", .02f, .3f, .35f, .03f) };
            var matched = ScreenContext.Extract(lines, new[] { "exploit", "exploiting" });
            Check(matched.Candidates.Length == 1 && !matched.Text.Contains("private"), "OCR must use matching form and stay in reading column");
            Check(ScreenContext.Extract(lines, new[] { "expl" }).Candidates.Length == 0, "Prefix matches must be rejected");
            Check(ScreenContext.Extract(new[] { new OcrLine("exploit", .5f, .3f, .2f, .03f) }, new[] { "exploit" }).Candidates.Length == 0, "Isolated word is insufficient context");
            var ambiguous = ScreenContext.Extract(lines.Concat(new[] { new OcrLine("They exploit an entirely different source of energy.", .02f, .6f, .4f, .03f) }), new[] { "exploit", "exploiting" });
            Check(ambiguous.Candidates.Length == 2 && ambiguous.Text.Length == 0, "Multiple contexts must require user selection");
            Check(ScreenContext.Sentences("They exploit one mechanism. Others exploit a different mechanism.", new[] { "exploit" }).Length == 2, "Repeated target in one paragraph requires an explicit sentence choice");
            var resources = Path.Combine(AppContext.BaseDirectory, "Resources"); var dictionary = new Dictionary(resources);
            Check(dictionary.Lookup("scenario") is { Length: > 0 }, "Bundled dictionary must be usable");
            Check(dictionary.Forms("exploit").Contains("exploiting"), "Bundled word-form lookup must work");
            // Native OCR smoke test uses only a generated test image, never the user's screen.
            using var bitmap = new Bitmap(1100, 120);
            using (var graphics = Graphics.FromImage(bitmap)) { graphics.Clear(Color.White); using var font = new Font("Arial", 30); graphics.DrawString("A dangerous scenario can be simulated safely.", font, Brushes.Black, new PointF(15, 25)); }
            using var png = new MemoryStream(); bitmap.Save(png, System.Drawing.Imaging.ImageFormat.Png);
            using var engine = new TesseractEngine(Path.Combine(resources, "tessdata"), "eng", EngineMode.LstmOnly);
            using var pix = Pix.LoadFromMemory(png.ToArray()); using var page = engine.Process(pix, PageSegMode.SingleLine);
            Check(page.GetText().Contains("scenario", StringComparison.OrdinalIgnoreCase), "Packaged native OCR engine and language data must recognize generated English text");
            Console.WriteLine($"PASS: {count} Windows storage/config/dictionary/context/native-OCR checks.");
        }
        finally { if (Directory.Exists(root)) Directory.Delete(root, true); }
    }
}
