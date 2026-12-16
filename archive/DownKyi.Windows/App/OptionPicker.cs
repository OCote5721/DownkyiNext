using System;
using System.Collections.Generic;
using System.Linq;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;

namespace DownKyi.Windows;

internal sealed partial class OptionPicker : Button
{
    private readonly TextBlock selectedLabel;
    private readonly RadioMenuFlyoutItem[] choices;
    private int selectedIndex = -1;

    public string? Header { get; }
    public IReadOnlyList<string> Items { get; }
    public event Action? SelectionChanged;
    public TextAlignment ValueAlignment { set => selectedLabel.TextAlignment = value; }

    public int SelectedIndex
    {
        get => selectedIndex;
        set
        {
            if (value == selectedIndex || value < -1 || value >= Items.Count)
                return;
            if (selectedIndex >= 0)
                choices[selectedIndex].IsChecked = false;
            selectedIndex = value;
            string text = value >= 0 ? Items[value] : "";
            if (value >= 0)
                choices[value].IsChecked = true;
            selectedLabel.Text = Caption(text);
            AutomationProperties.SetItemStatus(this, text);
            SelectionChanged?.Invoke();
        }
    }

    public OptionPicker(string name, string[] items, int selection, bool showHeader)
    {
        Items = items;
        Header = showHeader ? name : null;
        FontSize = 13;
        MinHeight = 28;
        selectedLabel = Ui.Text(Caption(""), FontSize);
        selectedLabel.TextWrapping = TextWrapping.NoWrap;
        selectedLabel.TextTrimming = TextTrimming.CharacterEllipsis;
        selectedLabel.VerticalAlignment = VerticalAlignment.Center;
        var content = Ui.Grid([Ui.Auto], Ui.Star, Ui.Auto);
        content.ColumnSpacing = 7;
        Ui.Put(content, selectedLabel);
        Ui.Put(content, new FontIcon { Glyph = "\uE70D", FontFamily = new FontFamily("Segoe MDL2 Assets"), FontSize = 10 }, column: 1);
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        Content = content;
        AutomationProperties.SetName(this, name);

        var menu = new MenuFlyout { Placement = FlyoutPlacementMode.BottomEdgeAlignedRight };
        string group = Guid.NewGuid().ToString("N");
        choices = items.Select((label, index) =>
        {
            var item = new RadioMenuFlyoutItem { Text = label, GroupName = group };
            item.Click += (_, _) => SelectedIndex = index;
            menu.Items.Add(item);
            return item;
        }).ToArray();
        menu.Opening += (_, _) =>
        {
            var style = new Style(typeof(MenuFlyoutPresenter));
            style.Setters.Add(new Setter(MinWidthProperty, ActualWidth));
            menu.MenuFlyoutPresenterStyle = style;
            for (int index = 0; index < choices.Length; index++)
                choices[index].IsChecked = index == SelectedIndex;
        };
        Flyout = menu;
        IsEnabled = items.Length > 0;
        SelectedIndex = selection;

        // Reserve the longest value while closed so keyboard and pointer selection use the same bounds.
        var measure = Ui.Text(size: FontSize);
        measure.Style = Ui.Style("AppText");
        measure.TextWrapping = TextWrapping.NoWrap;
        double longest = 0;
        foreach (string item in items)
        {
            measure.Text = Caption(item);
            measure.Measure(new global::Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
            longest = Math.Max(longest, measure.DesiredSize.Width);
        }
        Width = Math.Clamp(Math.Ceiling(longest) + 42, 76, 290);
    }

    private string Caption(string text) => Header is null ? text : $"{Header}  {text}";
}
