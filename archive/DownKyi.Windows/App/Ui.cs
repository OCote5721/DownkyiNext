using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Text;
using Windows.System;

namespace DownKyi.Windows;

internal static class Ui
{
    public static TextBlock Text(string text = "", double size = 14, bool secondary = false, bool bold = false)
    {
        var label = new TextBlock { Text = text, FontSize = size, TextWrapping = TextWrapping.Wrap };
        if (secondary)
            label.Style = Style("SecondaryText");
        if (bold)
            label.FontWeight = FontWeights.SemiBold;
        return label;
    }

    public static Style Style(string key)
    {
        object resource = Application.Current.Resources[key];
        if (resource is Style style)
            return style;
        // AOT may return an untyped WinRT wrapper from the resource dictionary.
        return Microsoft.UI.Xaml.Style.FromAbi(((WinRT.IWinRTObject)resource).NativeObject.ThisPtr);
    }

    public static SymbolIcon Icon(Symbol symbol) => new(symbol);

    public static DataTemplate ListRowTemplate()
    {
        object resource = Application.Current.Resources["ListRowTemplate"];
        return resource is DataTemplate template ? template : DataTemplate.FromAbi(((WinRT.IWinRTObject)resource).NativeObject.ThisPtr);
    }

    public static Button Button(string label, Action click, bool accent = false, Symbol? icon = null)
    {
        var button = new Button
        {
            Content = icon is { } symbol ? Row(6, Icon(symbol), Text(label)) : label,
            VerticalAlignment = VerticalAlignment.Center
        };
        AutomationProperties.SetName(button, label);
        if (accent)
            button.Style = Style("AccentButtonStyle");
        button.Click += (_, _) => click();
        return button;
    }

    public static CheckBox Check(string label, bool value, Action<bool> change)
    {
        var box = new CheckBox { Content = label, IsChecked = value };
        AutomationProperties.SetName(box, label);
        box.Checked += (_, _) => change(true);
        box.Unchecked += (_, _) => change(false);
        return box;
    }

    public static ComboBox Pick<T>(string label, IEnumerable<T> values, T current, Func<T, string> describe,
        Action<T> change, bool header = true)
    {
        var options = values.ToArray();
        var combo = new ComboBox
        {
            Header = header ? label : null, ItemsSource = options.Select(describe).ToArray(), MinWidth = 92,
            SelectedIndex = Array.FindIndex(options, value => EqualityComparer<T>.Default.Equals(value, current))
        };
        AutomationProperties.SetName(combo, label);
        combo.SelectionChanged += (_, _) =>
        {
            if (combo.SelectedIndex >= 0)
                change(options[combo.SelectedIndex]);
        };
        return combo;
    }

    public static TextBox Field(string label, string value, string placeholder, Action endEditing, Action<TextBox>? cancelEdit = null)
    {
        var field = new TextBox { Header = label, Text = value, PlaceholderText = placeholder };
        AutomationProperties.SetName(field, label);
        ConfigureEditor(field, endEditing, cancelEdit);
        return field;
    }

    public static NumberBox Number(string label, int value, int min, int max, Action endEditing, Action<int>? change = null)
    {
        var box = new NumberBox
        {
            Header = label, Minimum = min, Maximum = max, Value = Math.Clamp(value, min, max),
            SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact, MinWidth = 100
        };
        AutomationProperties.SetName(box, label);
        TextBox? editor = null;
        box.Loaded += (_, _) => ConfigureInnerEditor();
        box.SizeChanged += (_, _) => ConfigureInnerEditor();
        box.GettingFocus += (_, _) => ConfigureInnerEditor();
        void ConfigureInnerEditor()
        {
            if (FindTemplateElement(box, "InputBox") is TextBox inner && inner != editor)
            {
                editor = inner;
                ConfigureEditor(inner, endEditing, field => field.Text = box.Value.ToString(CultureInfo.CurrentCulture));
            }
        }
        box.ValueChanged += (_, args) =>
        {
            if (double.IsFinite(args.NewValue))
                change?.Invoke((int)args.NewValue);
        };
        return box;
    }

    private static void ConfigureEditor(TextBox field, Action endEditing, Action<TextBox>? cancelEdit)
    {
        field.IsSpellCheckEnabled = false;
        field.IsTextPredictionEnabled = false;
        field.Loaded += (_, _) => HideClearButton();
        HideClearButton();
        field.PreviewKeyDown += (_, args) =>
        {
            if (args.Key != VirtualKey.Escape)
                return;
            args.Handled = true;
            cancelEdit?.Invoke(field);
            endEditing();
        };

        void HideClearButton()
        {
            if (FindTemplateElement(field, "DeleteButton") is Button button)
            {
                // The native visual state still controls Visibility. Keep its clear button out of the layout and hit testing.
                button.MinWidth = button.Width = button.MaxWidth = 0;
                button.IsHitTestVisible = false;
                button.Opacity = 0;
            }
        }
    }

    public static FrameworkElement? FindTemplateElement(DependencyObject element, string name)
    {
        if (element is FrameworkElement view && view.Name == name)
            return view;
        for (int index = 0; index < VisualTreeHelper.GetChildrenCount(element); index++)
            if (FindTemplateElement(VisualTreeHelper.GetChild(element, index), name) is { } found)
                return found;
        return null;
    }

    public static StackPanel Row(double spacing, params UIElement[] content) => Arrange(Orientation.Horizontal, spacing, content);
    public static StackPanel Column(double spacing, params UIElement[] content) => Arrange(Orientation.Vertical, spacing, content);

    private static StackPanel Arrange(Orientation orientation, double spacing, UIElement[] content)
    {
        var panel = new StackPanel { Orientation = orientation, Spacing = spacing };
        foreach (var child in content)
            panel.Children.Add(child);
        return panel;
    }

    public static Grid Grid(GridLength[] rows, params GridLength[] columns)
    {
        var grid = new Grid();
        foreach (GridLength height in rows)
            grid.RowDefinitions.Add(new RowDefinition { Height = height });
        foreach (GridLength width in columns)
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
        return grid;
    }

    public static readonly GridLength Auto = GridLength.Auto;
    public static readonly GridLength Star = new(1, GridUnitType.Star);

    public static void Put(Grid grid, FrameworkElement element, int row = 0, int column = 0)
    {
        Microsoft.UI.Xaml.Controls.Grid.SetRow(element, row);
        Microsoft.UI.Xaml.Controls.Grid.SetColumn(element, column);
        grid.Children.Add(element);
    }

    public static Border Card(UIElement content, double padding = 14) =>
        new() { Style = Style("SurfaceCard"), Child = content, Padding = new(padding) };

    public static Border Separator() => new() { Style = Style("SeparatorLine") };

    public static ScrollViewer Scroll(UIElement content) => new()
    {
        Content = content, HorizontalScrollMode = ScrollMode.Disabled,
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto
    };

    public static FrameworkElement Empty(Symbol symbol, string message)
    {
        var icon = Icon(symbol);
        icon.HorizontalAlignment = HorizontalAlignment.Center;
        icon.Width = icon.Height = 30;
        var text = Text(message, secondary: true);
        text.TextAlignment = TextAlignment.Center;
        var content = Column(8, icon, text);
        content.HorizontalAlignment = HorizontalAlignment.Center;
        content.VerticalAlignment = VerticalAlignment.Center;
        content.Margin = new(12);
        return content;
    }

    public static FrameworkElement FormSection(string title, params UIElement[] content) =>
        Column(7, Text(title, 13, secondary: true, bold: true), Card(Column(9, content)));

    public static HyperlinkButton Link(string text, string url) => new() { Content = text, NavigateUri = new Uri(url) };
}
