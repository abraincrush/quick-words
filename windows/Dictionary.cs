using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Data.Sqlite;

namespace QuickWords;

public sealed class Dictionary
{
    public string FilePath { get; }
    private readonly Dictionary<string, string> curated;
    public Dictionary(string resources)
    {
        FilePath = Path.Combine(resources, "EnglishChinese.sqlite");
        var path = Path.Combine(resources, "CommonMeanings.json");
        curated = File.Exists(path) ? JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(path)) ?? new() : new();
    }
    private List<string> Query(string sql, string word)
    {
        using var db = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = FilePath, Mode = SqliteOpenMode.ReadOnly }.ToString());
        db.Open(); using var cmd = db.CreateCommand(); cmd.CommandText = sql; cmd.Parameters.AddWithValue("$word", NotebookStore.Key(word));
        using var reader = cmd.ExecuteReader(); var values = new List<string>(); while (reader.Read()) values.Add(reader.GetString(0)); return values;
    }
    public string? Lookup(string word)
    {
        if (curated.TryGetValue(NotebookStore.Key(word), out var known)) return known;
        var exact = Query("SELECT meaning FROM entries WHERE word=$word COLLATE NOCASE LIMIT 1", word).FirstOrDefault();
        if (exact != null && !Regex.IsMatch(exact, @"^\s*(?:[A-Za-z]+\.\s*)?[A-Za-z][A-Za-z' -]*的(?:过去式|过去分词|现在分词|第三人称单数|复数|比较级|最高级)[。\s]*$")) return Brief(exact);
        foreach (var meaning in Query("SELECT e.meaning FROM forms f JOIN entries e ON e.word=f.lemma COLLATE NOCASE WHERE f.form=$word COLLATE NOCASE ORDER BY length(f.lemma),f.lemma LIMIT 8", word)) if (Brief(meaning) is { Length: > 0 } brief) return brief;
        return exact == null ? null : Brief(exact);
    }
    public string[] Forms(string word)
    {
        var forms = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { word.Trim() };
        if (word.Contains(' ')) return forms.ToArray();
        var lemmas = Query("SELECT lemma FROM forms WHERE form=$word COLLATE NOCASE LIMIT 8", word);
        lemmas.Add(word.Trim());
        foreach (var lemma in lemmas)
        {
            forms.Add(lemma);
            foreach (var form in Query("SELECT form FROM forms WHERE lemma=$word COLLATE NOCASE LIMIT 24", lemma)) forms.Add(form);
        }
        return forms.Take(32).ToArray();
    }
    public static bool HasChinese(string text) => Regex.IsMatch(text, @"\p{IsCJKUnifiedIdeographs}");
    public static string Brief(string value)
    {
        var lines = value.Replace("\\n", "\n").Split('\n').Select(s => s.Trim()).Where(HasChinese).ToArray();
        var first = lines.FirstOrDefault(s => !s.StartsWith('[') && !s.StartsWith('【')) ?? lines.FirstOrDefault() ?? "";
        first = Regex.Replace(first, @"^\s*(?:(?:n|v|vi|vt|adj|adv|a|ad|prep|pron|conj|interj|int|num|pl|aux|abbr|art|det)\.[ /&]*)+", "");
        first = Regex.Replace(first, @"^\s*(?:\[[^\]]*\]|【[^】]*】)\s*", "");
        var senses = first.Split(',', '，', ';', '；').Select(s => s.Trim()).Where(s => s.Length > 0 && HasChinese(s)).ToArray();
        return senses.Length == 0 ? first : senses[0];
    }
}
