using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;

namespace QuickWords;

public sealed class NotebookStore
{
    public string Folder { get; }
    public string FilePath => Path.Combine(Folder, "words.json");
    private string Backup => Path.Combine(Folder, "words.backup.json");
    public Notebook Book { get; private set; } = new();
    public bool Writable { get; private set; } = true;
    public string? RecoveryMessage { get; private set; }
    public NotebookStore(string folder)
    {
        Folder = folder;
        try
        {
            Directory.CreateDirectory(folder);
            if (!File.Exists(FilePath)) return;
            try { Book = Decode(File.ReadAllBytes(FilePath)); }
            catch
            {
                Book = Decode(File.ReadAllBytes(Backup));
                File.Copy(FilePath, Path.Combine(folder, "words-unreadable-" + DateTime.UtcNow.Ticks + ".json"));
                AtomicWrite(FilePath, JsonSerializer.SerializeToUtf8Bytes(Book, JsonFiles.Options));
                RecoveryMessage = "已从上次备份恢复。无法读取的原文件已保留。";
            }
        }
        catch { Writable = false; RecoveryMessage = "词本暂时无法读取，原文件未改动。请检查记录文件夹。"; }
    }
    public static string Key(string text) => text.Trim().ToLowerInvariant();
    public static Notebook Decode(byte[] bytes)
    {
        if (bytes.Length > 30_000_000) throw new InvalidDataException("备份文件过大。");
        var b = JsonSerializer.Deserialize<Notebook>(bytes, JsonFiles.Options) ?? throw new InvalidDataException("备份为空。");
        if (b.Version != 1 || b.Words == null || b.Words.Count > 100000 || b.Words.Select(w => w.Id).Distinct().Count() != b.Words.Count || b.Words.Any(w => string.IsNullOrWhiteSpace(w.Text) || w.Text.Length > 200 || w.Meaning == null || w.Meaning.Length > 5000 || (w.Ai != null && (w.Ai.Explanation == null || w.Ai.Context == null || w.Ai.Context.Length > 3500))) || b.DraftWord == null || b.DraftMeaning == null || b.DraftWord.Length > 200 || b.DraftMeaning.Length > 5000) throw new InvalidDataException("不是有效的单词本备份。");
        return b;
    }
    public static void AtomicWrite(string path, byte[] bytes)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None)) { stream.Write(bytes); stream.Flush(true); }
            File.Move(temp, path, true);
        }
        finally { if (File.Exists(temp)) File.Delete(temp); }
    }
    private void Commit(Notebook b)
    {
        if (!Writable) throw new IOException("词本不可写，内容尚未保存。");
        var bytes = JsonSerializer.SerializeToUtf8Bytes(b, JsonFiles.Options); Decode(bytes);
        if (File.Exists(FilePath)) AtomicWrite(Backup, JsonSerializer.SerializeToUtf8Bytes(Book, JsonFiles.Options));
        AtomicWrite(FilePath, bytes); Book = b;
    }
    public void Draft(string text, string meaning, SavedAI? ai = null)
    {
        if (text == Book.DraftWord && meaning == Book.DraftMeaning && ai == Book.DraftAI) return;
        Commit(Book with { DraftWord = text, DraftMeaning = meaning, DraftAI = ai });
    }
    public void Save(string text, string meaning, SavedAI? ai = null)
    {
        text = text.Trim(); meaning = meaning.Trim();
        if (text.Length is 0 or > 200 || meaning.Length > 5000) throw new InvalidDataException("单词最多 200 字，释义最多 5000 字。");
        var words = Book.Words.ToList(); var index = words.FindIndex(w => Key(w.Text) == Key(text));
        if (index >= 0) words[index] = words[index] with { Text = text, Meaning = meaning.Length == 0 ? words[index].Meaning : meaning, Ai = ai ?? words[index].Ai, Updated = DateTimeOffset.UtcNow };
        else words.Add(new WordEntry { Text = text, Meaning = meaning, Ai = ai });
        Commit(Book with { Words = words, DraftWord = "", DraftMeaning = "", DraftEditing = null, DraftAI = null });
    }
    public WordEntry Remove(Guid id)
    {
        var entry = Book.Words.First(w => w.Id == id);
        Commit(Book with { Words = Book.Words.Where(w => w.Id != id).ToList() }); return entry;
    }
    public void Restore(WordEntry entry)
    {
        if (Book.Words.Any(w => Key(w.Text) == Key(entry.Text))) throw new InvalidOperationException("已有同名单词，没有覆盖现有记录。");
        Commit(Book with { Words = Book.Words.Append(entry).ToList() });
    }
    public int Import(byte[] bytes)
    {
        var incoming = Decode(bytes); var words = Book.Words.ToList(); var count = 0;
        foreach (var item in incoming.Words)
        {
            if (words.Any(w => Key(w.Text) == Key(item.Text))) continue;
            words.Add(words.Any(w => w.Id == item.Id) ? item with { Id = Guid.NewGuid() } : item); count++;
        }
        Commit(Book with { Words = words }); return count;
    }
    public byte[] Export() => JsonSerializer.SerializeToUtf8Bytes(Book, JsonFiles.Options);
    public byte[] ExportText() => Encoding.UTF8.GetBytes(string.Join("\n", Book.Words.OrderByDescending(w => w.Updated).Select(w => w.Text + "\t" + w.Meaning.Replace("\n", "；"))));
}
