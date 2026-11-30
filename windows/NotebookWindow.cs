using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Microsoft.Win32;

namespace QuickWords;

internal sealed class NotebookWindow : Window
{
    private readonly NotebookStore store;
    private readonly TextBox search;
    private readonly ListBox list;
    private readonly Button undo;
    private WordEntry? removed;
    public NotebookWindow(NotebookStore store)
    {
        this.store = store; Title = "词本"; Width = 350; Height = 480; MinWidth = 300; MinHeight = 300; Background = Brushes.White; WindowStartupLocation = WindowStartupLocation.CenterScreen;
        var grid = new Grid { Margin = new Thickness(16) }; grid.RowDefinitions.Add(new() { Height = GridLength.Auto }); grid.RowDefinitions.Add(new() { Height = new GridLength(1, GridUnitType.Star) }); grid.RowDefinitions.Add(new() { Height = GridLength.Auto });
        search = new TextBox { Padding = new Thickness(8), Margin = new Thickness(0, 0, 0, 12), FontSize = 15 }; System.Windows.Automation.AutomationProperties.SetName(search, "搜索词本"); grid.Children.Add(search);
        list = new ListBox { BorderThickness = new Thickness(0), Background = Brushes.Transparent, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        var template = new DataTemplate(typeof(WordEntry)); var stack = new FrameworkElementFactory(typeof(StackPanel)); stack.SetValue(FrameworkElement.MarginProperty, new Thickness(7, 5, 7, 8));
        var name = new FrameworkElementFactory(typeof(TextBlock)); name.SetBinding(TextBlock.TextProperty, new System.Windows.Data.Binding("Text")); name.SetValue(TextBlock.FontSizeProperty, 17.0); stack.AppendChild(name);
        var meaning = new FrameworkElementFactory(typeof(TextBlock)); meaning.SetBinding(TextBlock.TextProperty, new System.Windows.Data.Binding("Meaning")); meaning.SetValue(TextBlock.FontSizeProperty, 13.0); meaning.SetValue(TextBlock.ForegroundProperty, Ui.Muted); meaning.SetValue(TextBlock.TextTrimmingProperty, TextTrimming.CharacterEllipsis); stack.AppendChild(meaning); template.VisualTree = stack; list.ItemTemplate = template;
        Grid.SetRow(list, 1); grid.Children.Add(list);
        list.PreviewMouseLeftButtonUp += (_, e) => { if (ItemsControl.ContainerFromElement(list, e.OriginalSource as DependencyObject) is ListBoxItem item && item.DataContext is WordEntry word) Ui.ShowSaved(word); };
        list.KeyDown += (_, e) => { if (e.Key == Key.Enter && list.SelectedItem is WordEntry word) { e.Handled = true; Ui.ShowSaved(word); } };
        search.TextChanged += (_, _) => Refresh();
        var buttons = new WrapPanel();
        buttons.Children.Add(Ui.Button("删除", () => { if (list.SelectedItem is not WordEntry word) return; try { removed = store.Remove(word.Id); Refresh(); } catch (Exception e) { Ui.Error(e); } }));
        undo = Ui.Button("撤销删除", () => { if (removed == null) return; try { store.Restore(removed); removed = null; Refresh(); } catch (Exception e) { Ui.Error(e); } }); buttons.Children.Add(undo);
        var more = Ui.Button("备份…", () => { }); var menu = new ContextMenu(); more.Click += (_, _) => { menu.PlacementTarget = more; menu.IsOpen = true; };
        void Item(string name, Action action) { var item = new MenuItem { Header = name }; item.Click += (_, _) => action(); menu.Items.Add(item); }
        Item("导出完整备份（JSON）", () => Export(true)); Item("导出单词文本", () => Export(false)); Item("导入备份（仅添加新词）", Import); buttons.Children.Add(more);
        Grid.SetRow(buttons, 2); grid.Children.Add(buttons); Content = grid; Refresh();
    }
    public void Refresh()
    {
        var query = search.Text.Trim(); list.ItemsSource = store.Book.Words.Where(w => query.Length == 0 || w.Text.Contains(query, StringComparison.OrdinalIgnoreCase) || w.Meaning.Contains(query, StringComparison.OrdinalIgnoreCase)).OrderByDescending(w => w.Updated).ToArray();
        undo.IsEnabled = removed != null; Title = "词本 · " + store.Book.Words.Count;
    }
    private void Export(bool json)
    {
        var dialog = new SaveFileDialog { FileName = "随手记词-" + DateTime.Now.ToString("yyyy-MM-dd"), DefaultExt = json ? ".json" : ".txt", Filter = json ? "JSON 备份|*.json" : "文本文件|*.txt" };
        if (dialog.ShowDialog(this) != true) return;
        try { NotebookStore.AtomicWrite(dialog.FileName, json ? store.Export() : store.ExportText()); } catch (Exception e) { Ui.Error(e); }
    }
    private void Import()
    {
        var dialog = new OpenFileDialog { Filter = "JSON 备份|*.json", Multiselect = false };
        if (dialog.ShowDialog(this) != true) return;
        try { if (new FileInfo(dialog.FileName).Length > 30_000_000) throw new InvalidDataException("备份文件过大。"); var count = store.Import(File.ReadAllBytes(dialog.FileName)); Refresh(); MessageBox.Show($"已添加 {count} 个新词，已有词条保持不变。", "词本"); } catch (Exception e) { Ui.Error(e); }
    }
}
