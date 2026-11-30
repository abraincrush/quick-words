using System;
using System.IO;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace QuickWords;

public static class AiClient
{
    public static async Task<Explanation> Explain(ApiConfig config, string word, string context, string sentence, CancellationToken token)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token);
        deadline.CancelAfter(TimeSpan.FromSeconds(65)); token = deadline.Token;
        config.Validate();
        if (word.Length is 0 or > 200 || context.Length is 0 or > 3500) throw new ArgumentException("请提供单词和可靠上下文（最多 3500 字符）。");
        var key = Credentials.Read(config) ?? throw new InvalidOperationException("请先在“AI 设置”里粘贴自己的 API 密钥。");
        var prompt = await File.ReadAllTextAsync(Path.Combine(AppContext.BaseDirectory, "Resources", "AI-prompt.txt"), token);
        var input = JsonSerializer.Serialize(new { word, context, selected_sentence = sentence.Length <= 2000 ? sentence : "", source_title = "当前窗口识别" });
        var payload = new { model = config.Model.Trim(), messages = new[] { new { role = "system", content = prompt }, new { role = "user", content = input } }, response_format = new { type = "json_object" }, stream = false, max_tokens = 3200, temperature = 0.3 };
        using var handler = new HttpClientHandler { AllowAutoRedirect = false };
        using var client = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(65) };
        using var request = new HttpRequestMessage(HttpMethod.Post, config.Endpoint.AbsoluteUri.TrimEnd('/') + "/chat/completions");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
        request.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");
        using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, token);
        if (!response.IsSuccessStatusCode)
        {
            var message = (int)response.StatusCode switch { 401 => "密钥未通过验证。", 402 => "API 余额不足。", 403 => "该服务拒绝了请求。", 429 => "请求过于频繁，稍后重试。", _ => $"API 请求失败（HTTP {(int)response.StatusCode}）。" };
            throw new IOException(message);
        }
        using var stream = await response.Content.ReadAsStreamAsync(token); using var body = new MemoryStream();
        var buffer = new byte[8192]; int length;
        while ((length = await stream.ReadAsync(buffer, token)) > 0) { if (body.Length + length > 300_000) throw new IOException("AI 返回内容过大。"); await body.WriteAsync(buffer.AsMemory(0, length), token); }
        using var envelope = JsonDocument.Parse(body.ToArray());
        var choice = envelope.RootElement.GetProperty("choices")[0];
        if (choice.GetProperty("finish_reason").GetString() != "stop") throw new IOException("AI 解释尚未完整返回，请重试。");
        var text = choice.GetProperty("message").GetProperty("content").GetString() ?? "";
        using var content = JsonDocument.Parse(text);
        string[] required = { "short_meaning", "basic_meaning", "scene_reconstruction", "sentence_translation", "native_intuition", "why_this_word", "usage_feel", "comparison", "memory_hook", "example_en", "example_zh", "uncertainty" };
        if (content.RootElement.ValueKind != JsonValueKind.Object || Array.Exists(required, name => !content.RootElement.TryGetProperty(name, out var value) || value.ValueKind != JsonValueKind.String)) throw new IOException("AI 返回的解释不完整，请重试。");
        var result = JsonSerializer.Deserialize<Explanation>(text, JsonFiles.Options) ?? throw new IOException("AI 解释格式不正确。");
        if (result.ShortMeaning.Length is 0 or > 36 || !Dictionary.HasChinese(result.ShortMeaning) || string.IsNullOrWhiteSpace(result.BasicMeaning) || string.IsNullOrWhiteSpace(result.Intuition) || string.IsNullOrWhiteSpace(result.Why)) throw new IOException("AI 未返回完整的释义和词性，请重新解释。");
        return result;
    }
}
