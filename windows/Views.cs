using System;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;

namespace QuickWords;

internal static class Ui
{
    public static readonly Brush Ink = new SolidColorBrush(Color.FromRgb(38, 38, 38));
    public static readonly Brush Muted = new SolidColorBrush(Color.FromRgb(118, 118, 118));
    public static TextBlock Label(string text, double size = 14) => new() { Text = text, FontSize = size, Foreground = Ink, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 8) };
    public static Button Button(string text, Action action) { var b = new Button { Content = text, Padding = new Thickness(14, 6, 14, 6), Margin = new Thickness(0, 6, 10, 0), MinHeight = 30 }; b.Click += (_, _) => action(); return b; }
    public static Window Window(string title, double width = 560, double height = 650) => new() { Title = title, Width = width, Height = height, MinWidth = 380, MinHeight = 320, Background = Brushes.White, FontFamily = new FontFamily("Segoe UI"), Foreground = Ink, WindowStartupLocation = WindowStartupLocation.CenterScreen };
    public static void Error(Exception e) => MessageBox.Show(e is OperationCanceledException ? "操作已取消。" : e.Message, "随手记词", MessageBoxButton.OK, MessageBoxImage.Information);
    public static FlowDocument Document(string word, string meaning, SavedAI? saved)
    {
        var doc = new FlowDocument { FontFamily = new FontFamily("Segoe UI"), FontSize = 15, Foreground = Ink, PagePadding = new Thickness(22), ColumnWidth = double.PositiveInfinity };
        void Add(string text, double size, Brush color, double before = 0, FontWeight? weight = null)
        {
            if (string.IsNullOrWhiteSpace(text)) return;
            doc.Blocks.Add(new Paragraph(new Run(text)) { FontSize = size, Foreground = color, FontWeight = weight ?? FontWeights.Normal, LineHeight = size * 1.65, Margin = new Thickness(0, before, 0, 8) });
        }
        Add(word, 28, Ink, 0, FontWeights.SemiBold);
        Add(meaning, 19, Ink, 0, FontWeights.Medium);
        if (saved == null) { Add("还没有保存这个词的语境详解。", 13, Muted, 14); return doc; }
        foreach (var (heading, value) in saved.Explanation.Sections().Skip(1))
        {
            if (string.IsNullOrWhiteSpace(value)) continue;
            Add(heading, 12, Muted, 20, FontWeights.SemiBold); Add(value, 15, Ink);
        }
        if (!string.IsNullOrWhiteSpace(saved.Sentence)) { Add("原句", 12, Muted, 20); Add(saved.Sentence, 15, Ink); }
        Add("当时的上下文", 12, Muted, 20); Add(saved.Context, 15, Ink);
        Add(saved.Source + " · " + saved.GeneratedAt.ToLocalTime().ToString("yyyy-MM-dd HH:mm"), 12, Muted, 20);
        return doc;
    }
    public static void ShowSaved(WordEntry entry)
    {
        var window = Window("词本 · " + entry.Text);
        window.Content = new FlowDocumentScrollViewer { Document = Document(entry.Text, entry.Meaning, entry.Ai), IsToolBarVisible = false, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        window.Show();
    }
}

internal sealed class ExplainWindow
{
    private readonly Window window;
    private readonly TextBox context;
    private readonly TextBlock status;
    private readonly FlowDocumentScrollViewer body;
    private readonly Button use, retry;
    private readonly ComboBox choices;
    private readonly string word;
    private readonly string[] forms;
    private readonly SettingsStore settings;
    private readonly Func<bool> stillCurrent;
    private readonly Action<SavedAI> onSave;
    private CancellationTokenSource? request;
    private SavedAI? result;
    private bool programmatic;
    private int generation;
    private bool choosingSentence;
    private string selectedSentence = "";
    public ExplainWindow(string word, string[] forms, ContextResult capture, SettingsStore settings, Func<bool> stillCurrent, Action<SavedAI> onSave)
    {
        this.word = word; this.forms = forms; this.settings = settings; this.stillCurrent = stillCurrent; this.onSave = onSave;
        window = Ui.Window("语境解释 · " + word, 580, 760);
        var layout = new Grid { Margin = new Thickness(20) };
        layout.RowDefinitions.Add(new() { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new() { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new() { Height = new GridLength(110) });
        layout.RowDefinitions.Add(new() { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new() { Height = new GridLength(1, GridUnitType.Star) });
        layout.RowDefinitions.Add(new() { Height = GridLength.Auto });
        var title = Ui.Label(word, 26); layout.Children.Add(title);
        choices = new ComboBox { Margin = new Thickness(0, 0, 0, 8), Visibility = capture.Candidates.Length > 1 ? Visibility.Visible : Visibility.Collapsed };
        foreach (var candidate in capture.Candidates) choices.Items.Add(new ComboBoxItem { Content = candidate.Length > 110 ? candidate[..110] + "…" : candidate, Tag = candidate });
        Grid.SetRow(choices, 1); layout.Children.Add(choices);
        context = new TextBox { TextWrapping = TextWrapping.Wrap, AcceptsReturn = true, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(8), FontSize = 14, MaxLength = 3500 };
        Grid.SetRow(context, 2); layout.Children.Add(context);
        status = Ui.Label(capture.Message, 12); status.Foreground = Ui.Muted; status.Margin = new Thickness(0, 8, 0, 8); Grid.SetRow(status, 3); layout.Children.Add(status);
        body = new FlowDocumentScrollViewer { IsToolBarVisible = false, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }; Grid.SetRow(body, 4); layout.Children.Add(body);
        var actions = new DockPanel();
        use = Ui.Button("采用并保存", Save); use.IsEnabled = false; DockPanel.SetDock(use, Dock.Right); actions.Children.Add(use);
        retry = Ui.Button("解释这段上下文", () => _ = Explain()); actions.Children.Add(retry); Grid.SetRow(actions, 5); layout.Children.Add(actions);
        window.Content = layout;
        context.TextChanged += (_, _) => { if (!programmatic) { generation++; request?.Cancel(); result = null; selectedSentence = ""; choices.Visibility = Visibility.Collapsed; use.IsEnabled = false; retry.IsEnabled = true; status.Text = "上下文已修改，点击下方按钮重新解释。"; } };
        choices.SelectionChanged += (_, _) =>
        {
            if (choices.SelectedItem is not ComboBoxItem item) return;
            if (choosingSentence) selectedSentence = (string)item.Tag;
            else { SetContext((string)item.Tag); selectedSentence = ""; }
            _ = Explain();
        };
        window.Closed += (_, _) => { generation++; request?.Cancel(); request?.Dispose(); };
        SetContext(capture.Text); window.Show();
        if (capture.Candidates.Length == 1) _ = Explain();
    }
    private void SetContext(string text) { programmatic = true; context.Text = text; programmatic = false; }
    private async Task Explain()
    {
        if (!stillCurrent()) { status.Text = "输入框中的单词已改变，请重新按 Ctrl + 回车。"; return; }
        if (string.IsNullOrWhiteSpace(context.Text)) { status.Text = "请粘贴含目标词的原句和邻近上下文。"; return; }
        var sentences = ScreenContext.Sentences(context.Text, forms);
        if (sentences.Length == 0) { status.Text = "上下文中未找到目标词，请核对拼写和原句。"; return; }
        if (sentences.Length == 1) selectedSentence = sentences[0];
        else if (!sentences.Contains(selectedSentence))
        {
            choosingSentence = true; choices.Items.Clear(); choices.Visibility = Visibility.Visible;
            foreach (var sentence in sentences) choices.Items.Add(new ComboBoxItem { Content = sentence.Length > 110 ? sentence[..110] + "…" : sentence, Tag = sentence });
            status.Text = "这段文字有多个含目标词的句子，请选择正在读的那一句。"; return;
        }
        request?.Cancel(); request?.Dispose(); request = new(); var token = request.Token; var turn = ++generation; var source = context.Text.Trim();
        result = null; use.IsEnabled = false; retry.IsEnabled = false; status.Text = "正在结合上下文解释…";
        try
        {
            var answer = await AiClient.Explain(settings.Current, word, source, selectedSentence, token);
            if (turn != generation || token.IsCancellationRequested || !stillCurrent()) return;
            result = new SavedAI(answer, source, "屏幕识别 / 手动校对的上下文", DateTimeOffset.UtcNow, selectedSentence);
            body.Document = Ui.Document(word, answer.ShortMeaning, result);
            status.Text = "请核对原句；确认后点“采用并保存”。"; use.IsEnabled = true;
        }
        catch (OperationCanceledException) { if (turn == generation) status.Text = "请求已取消或超时，可以重试。"; }
        catch (Exception e) { if (turn == generation) status.Text = e is System.Net.Http.HttpRequestException ? "连接 API 失败，请检查网络和 AI 设置。" : e.Message; }
        finally { if (turn == generation) retry.IsEnabled = true; }
    }
    private void Save()
    {
        if (result == null || !stillCurrent()) { status.Text = "输入的单词已改变，请重新解释。"; use.IsEnabled = false; return; }
        try { onSave(result); window.Close(); } catch (Exception e) { Ui.Error(e); }
    }
}

internal static class SettingsWindow
{
    public static void Show(SettingsStore settings)
    {
        var window = Ui.Window("AI 设置", 470, 460); window.ResizeMode = ResizeMode.NoResize;
        var stack = new StackPanel { Margin = new Thickness(24) };
        stack.Children.Add(Ui.Label("粘贴一次密钥，即可使用", 21));
        stack.Children.Add(Ui.Label("默认使用 DeepSeek。密钥只保存在此 Windows 账号的凭据管理器中。", 13));
        stack.Children.Add(Ui.Label("请求地址", 12)); var endpoint = new TextBox { Text = settings.Current.BaseUrl, Padding = new Thickness(6), Margin = new Thickness(0, 0, 0, 12) }; stack.Children.Add(endpoint);
        stack.Children.Add(Ui.Label("模型名称", 12)); var model = new TextBox { Text = settings.Current.Model, Padding = new Thickness(6), Margin = new Thickness(0, 0, 0, 12) }; stack.Children.Add(model);
        stack.Children.Add(Ui.Label("新密钥（留空保留此地址已保存的密钥）", 12)); var secret = new PasswordBox { Padding = new Thickness(6), MaxLength = 2048 }; stack.Children.Add(secret);
        var state = Ui.Label("", 12); state.Margin = new Thickness(0, 8, 0, 8); stack.Children.Add(state);
        void Refresh()
        {
            try { state.Text = Credentials.Read(new(endpoint.Text, model.Text)) == null ? "此请求地址还没有保存密钥。" : "此请求地址的密钥已保存。"; }
            catch (Exception e) { state.Text = e.Message; }
        }
        endpoint.TextChanged += (_, _) => Refresh(); Refresh();
        var actions = new WrapPanel();
        actions.Children.Add(Ui.Button("保存", () =>
        {
            try
            {
                var config = new ApiConfig(endpoint.Text.Trim(), model.Text.Trim()); config.Validate();
                if (secret.Password.Length > 0) Credentials.Save(config, secret.Password);
                settings.Save(config); secret.Clear(); window.Close();
            }
            catch (Exception e) { Ui.Error(e); }
        }));
        actions.Children.Add(Ui.Button("移除此地址的密钥", () => { try { Credentials.Delete(new(endpoint.Text, model.Text)); secret.Clear(); Refresh(); } catch (Exception e) { Ui.Error(e); } }));
        stack.Children.Add(actions); window.Content = new ScrollViewer { Content = stack, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }; window.Show();
    }
}
