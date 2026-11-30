using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Tesseract;

namespace QuickWords;

public sealed class ReadingWindowTracker : IDisposable
{
    private readonly Native.WinEvent callback;
    private readonly IntPtr hook;
    public IntPtr LastWindow { get; private set; }
    public ReadingWindowTracker()
    {
        callback = (_, _, hwnd, _, _, _, _) => Remember(hwnd);
        hook = Native.SetWinEventHook(3, 3, IntPtr.Zero, callback, 0, 0, 0);
        Remember(Native.GetForegroundWindow());
    }
    private void Remember(IntPtr window)
    {
        if (window == IntPtr.Zero || !Native.IsWindowVisible(window)) return;
        Native.GetWindowThreadProcessId(window, out var pid);
        if (pid != Environment.ProcessId && pid != 0) LastWindow = window;
    }
    public void Dispose() { if (hook != IntPtr.Zero) Native.UnhookWinEvent(hook); GC.KeepAlive(callback); }
}

internal static class Native
{
    [StructLayout(LayoutKind.Sequential)] internal struct Rect { public int Left, Top, Right, Bottom; }
    internal delegate void WinEvent(IntPtr hook, uint ev, IntPtr window, int objectId, int childId, uint thread, uint time);
    [DllImport("user32.dll")] internal static extern IntPtr SetWinEventHook(uint eventMin, uint eventMax, IntPtr module, WinEvent callback, uint process, uint thread, uint flags);
    [DllImport("user32.dll")] internal static extern bool UnhookWinEvent(IntPtr hook);
    [DllImport("user32.dll")] internal static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] internal static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] internal static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] internal static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] internal static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint process);
    [DllImport("user32.dll")] internal static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] internal static extern bool PrintWindow(IntPtr hwnd, IntPtr dc, uint flags);
}

public sealed record OcrLine(string Text, float X, float Y, float Width, float Height);
public sealed record ContextResult(string[] Candidates, string Message)
{
    public string Text => Candidates.Length == 1 ? Candidates[0] : "";
}
public static class ScreenContext
{
    private static readonly SemaphoreSlim CaptureGate = new(1, 1);
    public static Task<ContextResult> Capture(IntPtr window, string[] forms, CancellationToken token) => Task.Run(() =>
    {
        if (!CaptureGate.Wait(0)) throw new IOException("上一次窗口识别仍在结束，请稍候；也可以粘贴上下文。");
        try
        {
        ValidateWindow(window); token.ThrowIfCancellationRequested();
        if (!Native.GetWindowRect(window, out var rect)) throw new IOException("无法读取当前阅读窗口的位置。");
        var width = rect.Right - rect.Left; var height = rect.Bottom - rect.Top;
        if (width < 160 || height < 100 || width > 8192 || height > 8192 || (long)width * height > 32_000_000) throw new IOException("当前窗口过大或不可见，请调整窗口后重试。");
        byte[] png;
        using (var bitmap = new Bitmap(width, height, PixelFormat.Format32bppArgb))
        {
            using (var graphics = Graphics.FromImage(bitmap))
            {
                graphics.Clear(Color.White);
                var dc = graphics.GetHdc();
                bool success;
                try { success = Native.PrintWindow(window, dc, 2); }
                finally { graphics.ReleaseHdc(dc); }
                if (!success) throw new IOException("这个应用不允许读取窗口画面。可粘贴目标句子后解释。");
            }
            ValidateWindow(window); token.ThrowIfCancellationRequested();
            using var memory = new MemoryStream(); bitmap.Save(memory, System.Drawing.Imaging.ImageFormat.Png); png = memory.ToArray();
        }
        var tessdata = Path.Combine(AppContext.BaseDirectory, "Resources", "tessdata");
        if (!File.Exists(Path.Combine(tessdata, "eng.traineddata"))) throw new IOException("缺少随软件附带的离线 OCR 语言文件。请完整解压安装包。");
        var lines = new List<OcrLine>();
        try
        {
            using var engine = new TesseractEngine(tessdata, "eng", EngineMode.LstmOnly);
            using var pix = Pix.LoadFromMemory(png);
            using var page = engine.Process(pix, PageSegMode.Auto);
            using var iterator = page.GetIterator(); iterator.Begin();
            do
            {
                token.ThrowIfCancellationRequested();
                if (!iterator.TryGetBoundingBox(PageIteratorLevel.TextLine, out var box)) continue;
                var text = iterator.GetText(PageIteratorLevel.TextLine)?.Trim();
                if (!string.IsNullOrEmpty(text)) lines.Add(new OcrLine(text, (float)box.X1 / width, (float)box.Y1 / height, (float)box.Width / width, (float)box.Height / height));
            } while (iterator.Next(PageIteratorLevel.TextLine));
        }
        catch (DllNotFoundException) { throw new IOException("OCR 组件尚不可用。请安装 Microsoft Visual C++ 2015–2022 x64 运行库，并完整解压软件。"); }
        catch (BadImageFormatException) { throw new IOException("OCR 组件版本不匹配，请使用完整的 Windows x64 安装包。"); }
        catch (TesseractException) { throw new IOException("离线 OCR 未能初始化，请检查语言文件和 Visual C++ x64 运行库。"); }
        finally { Array.Clear(png); }
        ValidateWindow(window); token.ThrowIfCancellationRequested();
        return Extract(lines, forms);
        }
        finally { CaptureGate.Release(); }
    }, token);
    public static string[] Sentences(string text, string[] forms)
    {
        var pattern = Pattern(forms);
        return Regex.Split(text.Trim(), @"(?<=[.!?])\s+|\r?\n+")
            .Select(s => s.Trim()).Where(s => s.Length > 0 && pattern.IsMatch(s)).Distinct().ToArray();
    }
    private static void ValidateWindow(IntPtr window)
    {
        if (window == IntPtr.Zero || !Native.IsWindow(window) || !Native.IsWindowVisible(window) || Native.IsIconic(window)) throw new IOException("请先打开阅读页面，再回到输入框按 Ctrl + 回车。");
        Native.GetWindowThreadProcessId(window, out var pid);
        if (pid == Environment.ProcessId) throw new IOException("没有找到之前的阅读窗口。");
        var foreground = Native.GetForegroundWindow(); Native.GetWindowThreadProcessId(foreground, out var activePid);
        if (foreground != window && activePid != Environment.ProcessId) throw new IOException("阅读窗口已切换，请回到目标页面后重试。");
    }
    public static Regex Pattern(string[] forms) => new(@"(?<![\p{L}\p{N}_])(?:" + string.Join('|', forms.Where(s => s.Length is > 0 and <= 200).Distinct(StringComparer.OrdinalIgnoreCase).Select(s => Regex.Escape(s.Trim()).Replace(@"\ ", @"\s+"))) + @")(?![\p{L}\p{N}_])", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    private static bool SameColumn(OcrLine a, OcrLine b)
    {
        var overlap = Math.Max(0, Math.Min(a.X + a.Width, b.X + b.Width) - Math.Max(a.X, b.X));
        return overlap >= Math.Min(a.Width, b.Width) * .55 && Math.Abs(a.X - b.X) <= Math.Max(.075, Math.Max(a.Width, b.Width) * .22);
    }
    private static string Joined(IEnumerable<string> lines, Regex pattern)
    {
        var text = "";
        foreach (var raw in lines)
        {
            var line = raw.Trim();
            if (text.EndsWith('-') && line.Length > 0 && char.IsLetter(line[0]))
            {
                var tail = text.Split(' ').Last(); var head = new string(line.TakeWhile(char.IsLetter).ToArray());
                if (pattern.IsMatch(tail[..^1] + head)) text = text[..^1];
                text += line;
            }
            else text += (text.Length == 0 ? "" : " ") + line;
        }
        return Regex.Replace(text.Replace('’', '\''), @"\s+", " ").Trim();
    }
    public static ContextResult Extract(IEnumerable<OcrLine> input, string[] forms)
    {
        if (forms.Length == 0 || forms.All(string.IsNullOrWhiteSpace)) return new(Array.Empty<string>(), "请先输入单词。");
        var pattern = Pattern(forms);
        var lines = input.Where(l => l.Width > 0 && l.Height > 0 && !l.Text.Contains("://")).OrderBy(l => l.Y).ThenBy(l => l.X).ToArray();
        var hits = new HashSet<int>(Enumerable.Range(0, lines.Length).Where(i => pattern.IsMatch(lines[i].Text)));
        for (var i = 0; i < lines.Length; i++)
        {
            var j = Enumerable.Range(0, lines.Length).Where(j => lines[j].Y > lines[i].Y && SameColumn(lines[i], lines[j])).OrderBy(j => lines[j].Y).FirstOrDefault(-1);
            if (j >= 0 && lines[j].Y - lines[i].Y <= Math.Max(lines[i].Height * 2.6, .035) && pattern.IsMatch(Joined(new[] { lines[i].Text, lines[j].Text }, pattern))) { hits.Add(i); hits.Add(j); }
        }
        var groups = new List<List<int>>();
        foreach (var hit in hits.Order())
        {
            var group = groups.FirstOrDefault(g => g.Any(i => SameColumn(lines[i], lines[hit]) && Math.Abs(lines[i].Y - lines[hit].Y) <= Math.Max(Math.Max(lines[i].Height, lines[hit].Height) * 3.2, .035)));
            if (group == null) groups.Add(new() { hit }); else group.Add(hit);
        }
        var candidates = new List<string>();
        foreach (var group in groups)
        {
            var column = Enumerable.Range(0, lines.Length).Where(i => SameColumn(lines[group[0]], lines[i])).ToList();
            var first = group.Min(i => column.IndexOf(i)); var last = group.Max(i => column.IndexOf(i)); var selected = column.GetRange(first, last - first + 1);
            foreach (var dir in new[] { -1, 1 })
            {
                var pos = dir < 0 ? first : last;
                for (var step = 0; step < 3; step++)
                {
                    var next = pos + dir; if (next < 0 || next >= column.Count) break;
                    var a = lines[column[pos]]; var b = lines[column[next]];
                    if (Math.Abs(a.Y - b.Y) > Math.Max(Math.Max(a.Height, b.Height) * 3, .045)) break;
                    selected.Add(column[next]); pos = next;
                }
            }
            var paragraph = Joined(selected.Distinct().Order().Select(i => lines[i].Text), pattern);
            if (paragraph.Length <= 3500 && Regex.Matches(paragraph, @"[A-Za-z]+(?:['-][A-Za-z]+)*").Count >= 6 && !candidates.Contains(paragraph)) candidates.Add(paragraph);
        }
        return new(candidates.Take(8).ToArray(), candidates.Count switch { 0 => "当前画面没有找到足够可靠的上下文。请把目标句子放到屏幕上，或粘贴原句。", 1 => "已从当前窗口识别原句附近文字。", _ => "这个词出现了多次，请选择正在读的那一处。" });
    }
}
