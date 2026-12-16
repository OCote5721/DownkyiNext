using System.Linq;
using System.Reflection;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace DownKyi.Windows;

internal static class BuildChannel
{
    private static readonly Assembly Assembly = typeof(BuildChannel).Assembly;
    private static readonly string Channel = Value("DownKyiBuildChannel")?.ToLowerInvariant() ?? "stable";
    public static bool IsDev => Channel == "dev";
    private static string? Value(string key) =>
        Assembly.GetCustomAttributes<AssemblyMetadataAttribute>().FirstOrDefault(value => value.Key == key)?.Value;

    public static FrameworkElement AboutLine()
    {
        string label = Channel switch
        {
            "dev" => "DEV",
            "beta" => "BETA " + Value("DownKyiBetaNumber"),
            _ => "RELEASE"
        };
        string style = Channel switch
        {
            "dev" => "BuildDevBadge",
            "beta" => "BuildBetaBadge",
            _ => "BuildReleaseBadge"
        };
        var version = Ui.Text(Assembly.GetName().Version?.ToString(3) ?? "");
        var build = Ui.Text("Build " + Value("DownKyiBuildNumber"), 13, secondary: true);
        version.VerticalAlignment = build.VerticalAlignment = VerticalAlignment.Center;
        var line = Ui.Row(8, version, Badge(label, style), build);
        AutomationProperties.SetName(line, "构建版本");
        return line;
    }

    public static FrameworkElement Ribbon()
    {
        var badge = Badge("DEV", "BuildDevBadge");
        badge.CornerRadius = new CornerRadius(2);
        badge.Padding = new Thickness(8, 2, 8, 2);
        badge.HorizontalAlignment = HorizontalAlignment.Right;
        badge.VerticalAlignment = VerticalAlignment.Top;
        badge.Margin = new Thickness(0, 14, 3, 0);
        badge.IsHitTestVisible = false;
        badge.RenderTransformOrigin = new(0.5, 0.5);
        badge.RenderTransform = new RotateTransform { Angle = 34 };
        return badge;
    }

    private static Border Badge(string label, string style)
    {
        var text = Ui.Text(label, 11);
        text.Style = Ui.Style("BuildBadgeText");
        return new Border { Style = Ui.Style(style), Child = text, CornerRadius = new(10),
            Padding = new(8, 2, 8, 2), VerticalAlignment = VerticalAlignment.Center, BorderThickness = new(1) };
    }
}
