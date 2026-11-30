using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace QuickWords;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        if (args.Contains("--self-test")) { try { SelfTests.Run(); return 0; } catch (Exception e) { Console.Error.WriteLine("SELF TEST FAILED: " + e); return 1; } }
        using var mutex = new Mutex(true, "Local\\QuickWords.Desktop", out var first);
        if (!first) { MessageBox.Show("随手记词已在运行，请点击任务栏通知区域里的图标。", "随手记词"); return 0; }
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "QuickWords");
        try
        {
            var store = new NotebookStore(folder);
            var settings = new SettingsStore(folder);
            var main = new FloatWindow(store, settings); app.MainWindow = main;
            app.Exit += (_, _) => main.Dispose(); main.Show();
            if (store.RecoveryMessage != null) MessageBox.Show(store.RecoveryMessage, "随手记词");
            if (settings.RecoveryMessage != null) MessageBox.Show(settings.RecoveryMessage, "随手记词");
            return app.Run();
        }
        catch (Exception e) { Ui.Error(e); return 1; }
    }
}

internal sealed class FloatWindow : Window, IDisposable
{
    private readonly NotebookStore store;
    private readonly SettingsStore settings;
    private readonly Dictionary dictionary;
    private readonly ReadingWindowTracker reader = new();
    private readonly Forms.NotifyIcon tray;
    private readonly TextBox input;
    private readonly TextBlock meaning;
    private readonly DispatcherTimer draftTimer;
    private NotebookWindow? notebook;
    private string readyWord = "", readyMeaning = "";
    private SavedAI? pendingAI;
    private int generation;
    private bool changing, busy, shuttingDown;
    private CancellationTokenSource? capture;

    public FloatWindow(NotebookStore store, SettingsStore settings)
    {
        this.store = store; this.settings = settings; dictionary = new Dictionary(Path.Combine(AppContext.BaseDirectory, "Resources"));
        Title = "随手记词"; Width = 230; Height = 46; WindowStyle = WindowStyle.None; ResizeMode = ResizeMode.NoResize; AllowsTransparency = true;
        Background = Brushes.Transparent; Topmost = true; ShowInTaskbar = false;
        var work = SystemParameters.WorkArea; Left = work.Right - Width - 24; Top = work.Bottom - Height - 70;
        var border = new Border { CornerRadius = new CornerRadius(11), Background = Brushes.White, BorderBrush = new SolidColorBrush(Color.FromRgb(205, 205, 205)), BorderThickness = new Thickness(1), Padding = new Thickness(13, 8, 13, 8) };
        var stack = new StackPanel(); border.Child = stack;
        input = new TextBox { FontSize = 17, FontFamily = new FontFamily("Segoe UI"), Background = Brushes.Transparent, Foreground = Ui.Ink, BorderThickness = new Thickness(0), Padding = new Thickness(0), MaxLength = 200 };
        System.Windows.Automation.AutomationProperties.SetName(input, "单词输入：回车查词，再回车保存；Ctrl 加回车查看语境解释");
        meaning = Ui.Label("", 13); meaning.Foreground = Ui.Muted; meaning.Margin = new Thickness(0, 4, 0, 0); meaning.Visibility = Visibility.Collapsed;
        stack.Children.Add(input); stack.Children.Add(meaning); Content = border;
        var contextMenu = new ContextMenu();
        void Menu(string label, Action action) { var item = new MenuItem { Header = label }; item.Click += (_, _) => action(); contextMenu.Items.Add(item); }
        Menu("词本 · Ctrl+L", OpenNotebook); Menu("结合当前页面解释 · Ctrl+Enter", () => _ = Explain()); Menu("AI 设置…", () => SettingsWindow.Show(settings)); Menu("隐藏输入框", Hide); Menu("退出", Quit); border.ContextMenu = contextMenu; input.ContextMenu = contextMenu;
        border.MouseLeftButtonDown += (_, e) => { if (e.OriginalSource == border) DragMove(); };
        draftTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(300) }; draftTimer.Tick += (_, _) => { draftTimer.Stop(); FlushDraft(); };
        input.TextChanged += (_, _) =>
        {
            if (changing) return;
            generation++; capture?.Cancel(); readyWord = ""; readyMeaning = ""; pendingAI = null; busy = false; Render("");
            draftTimer.Stop(); draftTimer.Start();
        };
        PreviewKeyDown += async (_, e) =>
        {
            if (e.Key == Key.L && Keyboard.Modifiers.HasFlag(ModifierKeys.Control)) { e.Handled = true; OpenNotebook(); }
            else if (e.Key == Key.Enter && !e.IsRepeat) { e.Handled = true; if (Keyboard.Modifiers.HasFlag(ModifierKeys.Control)) await Explain(); else await Enter(); }
            else if (e.Key == Key.Escape) { e.Handled = true; Hide(); }
        };
        changing = true; input.Text = store.Book.DraftWord; pendingAI = store.Book.DraftAI;
        if (!string.IsNullOrWhiteSpace(store.Book.DraftMeaning)) { readyMeaning = store.Book.DraftMeaning; readyWord = NotebookStore.Key(input.Text); Render(Dictionary.Brief(readyMeaning)); }
        changing = false;
        tray = new Forms.NotifyIcon { Icon = System.Drawing.SystemIcons.Application, Text = "随手记词", Visible = true };
        var trayMenu = new Forms.ContextMenuStrip();
        trayMenu.Items.Add("显示输入框", null, (_, _) => Reveal());
        trayMenu.Items.Add("查看词本", null, (_, _) => OpenNotebook());
        trayMenu.Items.Add("AI 设置…", null, (_, _) => SettingsWindow.Show(settings));
        trayMenu.Items.Add("打开记录文件夹", null, (_, _) => Process.Start(new ProcessStartInfo(store.Folder) { UseShellExecute = true }));
        trayMenu.Items.Add("退出", null, (_, _) => Quit()); tray.ContextMenuStrip = trayMenu; tray.DoubleClick += (_, _) => Reveal();
        Loaded += (_, _) => input.Focus();
        Closing += (_, e) => { if (!shuttingDown) { e.Cancel = true; Hide(); } };
    }
    private void Render(string text)
    {
        meaning.Text = text; meaning.Visibility = text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        Height = text.Length == 0 ? 46 : text.Length > 15 ? 92 : 73;
        Top = Math.Clamp(Top, SystemParameters.WorkArea.Top + 4, SystemParameters.WorkArea.Bottom - Height - 4);
    }
    private void Reveal() { Show(); Activate(); input.Focus(); }
    private bool FlushDraft()
    {
        try { store.Draft(input.Text, readyMeaning, pendingAI); return true; } catch (Exception e) { Ui.Error(e); return false; }
    }
    private void Commit(string word, string brief, SavedAI? ai)
    {
        store.Save(word, brief, ai);
        generation++; draftTimer.Stop(); changing = true; input.Clear(); readyWord = readyMeaning = ""; pendingAI = null; changing = false; busy = false; Render("");
        notebook?.Refresh(); Reveal();
    }
    private async Task Enter()
    {
        var word = input.Text.Trim(); if (word.Length == 0 || busy) return;
        var key = NotebookStore.Key(word);
        if (key == readyWord && readyMeaning.Length > 0) { try { Commit(word, readyMeaning, pendingAI); } catch (Exception e) { Ui.Error(e); } return; }
        var turn = generation; busy = true; Render("…");
        try
        {
            var existing = store.Book.Words.FirstOrDefault(w => NotebookStore.Key(w.Text) == key && w.Meaning.Length > 0);
            var value = existing?.Meaning ?? await Task.Run(() => dictionary.Lookup(word));
            if (turn != generation || NotebookStore.Key(input.Text) != key) return;
            if (string.IsNullOrWhiteSpace(value)) { Render("未收录，请检查拼写"); return; }
            readyWord = key; readyMeaning = value; pendingAI = existing?.Ai; Render(Dictionary.Brief(value)); FlushDraft();
        }
        catch { if (turn == generation) Render("词库暂不可用，请完整解压软件"); }
        finally { if (turn == generation) busy = false; }
    }
    private async Task Explain()
    {
        var word = input.Text.Trim(); if (word.Length == 0) return;
        capture?.Cancel(); capture?.Dispose(); capture = new(); var token = capture.Token; var turn = generation;
        var target = reader.LastWindow; ContextResult result; string[] forms = { word };
        FlushDraft();
        try
        {
            forms = dictionary.Forms(word);
            Hide();
            // Allow this overlay to leave the compositor; only the chosen window is captured.
            await Task.Delay(100, token);
            result = await ScreenContext.Capture(target, forms, token).WaitAsync(TimeSpan.FromSeconds(20), token);
        }
        catch (OperationCanceledException) { Show(); return; }
        catch (Exception e) { result = new(Array.Empty<string>(), e is TimeoutException ? "窗口识别超时。可在下方粘贴原句。" : e.Message); }
        finally { Show(); }
        if (turn != generation || token.IsCancellationRequested) return;
        _ = new ExplainWindow(word, forms, result, settings,
            () => generation == turn && NotebookStore.Key(input.Text) == NotebookStore.Key(word),
            saved => Commit(word, saved.Explanation.ShortMeaning, saved));
    }
    private void OpenNotebook()
    {
        if (notebook == null) { notebook = new NotebookWindow(store); notebook.Closed += (_, _) => notebook = null; }
        notebook.Refresh(); notebook.Show(); notebook.Activate();
    }
    private void Quit() { if (!FlushDraft()) return; shuttingDown = true; Application.Current.Shutdown(); }
    public void Dispose() { draftTimer.Stop(); capture?.Cancel(); capture?.Dispose(); tray.Visible = false; tray.Dispose(); reader.Dispose(); }
}
