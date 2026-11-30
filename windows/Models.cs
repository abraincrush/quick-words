using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace QuickWords;

public sealed record Explanation
{
    [JsonPropertyName("short_meaning")] public string ShortMeaning { get; init; } = "";
    [JsonPropertyName("basic_meaning")] public string? BasicMeaning { get; init; }
    [JsonPropertyName("scene_reconstruction")] public string Scene { get; init; } = "";
    [JsonPropertyName("sentence_translation")] public string Translation { get; init; } = "";
    [JsonPropertyName("native_intuition")] public string Intuition { get; init; } = "";
    [JsonPropertyName("why_this_word")] public string Why { get; init; } = "";
    [JsonPropertyName("usage_feel")] public string Usage { get; init; } = "";
    [JsonPropertyName("comparison")] public string Comparison { get; init; } = "";
    [JsonPropertyName("memory_hook")] public string Memory { get; init; } = "";
    [JsonPropertyName("example_en")] public string ExampleEn { get; init; } = "";
    [JsonPropertyName("example_zh")] public string ExampleZh { get; init; } = "";
    [JsonPropertyName("uncertainty")] public string Uncertainty { get; init; } = "";
    public IEnumerable<(string Heading, string Text)> Sections()
    {
        yield return ("这里的意思", ShortMeaning);
        yield return ("词语本意", BasicMeaning ?? "");
        yield return ("先回到这句话里", Scene);
        yield return ("原句译文", Translation);
        yield return ("这个词给人的感觉", Intuition);
        yield return ("为什么这里用它", Why);
        yield return ("怎样自然地用", Usage);
        yield return ("换一个词会怎样", Comparison);
        yield return ("这样记", Memory);
        yield return ("再看一个例句", ExampleEn + "\n" + ExampleZh);
        yield return ("需要留意", Uncertainty);
    }
}

public sealed record SavedAI(Explanation Explanation, string Context, string Source, DateTimeOffset GeneratedAt, string? Sentence = null);
public sealed record WordEntry
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public string Text { get; init; } = "";
    public string Meaning { get; init; } = "";
    public DateTimeOffset Created { get; init; } = DateTimeOffset.UtcNow;
    public DateTimeOffset Updated { get; init; } = DateTimeOffset.UtcNow;
    public SavedAI? Ai { get; init; }
}
public sealed record Notebook
{
    public int Version { get; init; } = 1;
    public List<WordEntry> Words { get; init; } = new();
    public string DraftWord { get; init; } = "";
    public string DraftMeaning { get; init; } = "";
    public Guid? DraftEditing { get; init; }
    public SavedAI? DraftAI { get; init; }
}
public static class JsonFiles
{
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        WriteIndented = true,
        Converters = { new IsoDateConverter() }
    };
    private sealed class IsoDateConverter : JsonConverter<DateTimeOffset>
    {
        public override DateTimeOffset Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options) => DateTimeOffset.Parse(reader.GetString()!, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal);
        public override void Write(Utf8JsonWriter writer, DateTimeOffset value, JsonSerializerOptions options) => writer.WriteStringValue(value.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture));
    }
}
