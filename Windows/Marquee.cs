using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using ScrollBar = System.Windows.Controls.Primitives.ScrollBar;
using Rectangle = System.Windows.Shapes.Rectangle;

namespace SATF;

/// Kéo chuột để vẽ khung quét chọn như trên Desktop. Giữ Ctrl hoặc Shift thì cộng thêm vào nhóm đang chọn.
/// shortcut: không tự cuộn khi quét tới mép; cần khi hay để hàng chục file.
public static class Marquee
{
    public record Item(FrameworkElement View, bool Selected, Action<bool> Select);

    /// `canStart`: được bắt đầu quét từ chỗ vừa bấm không (khay thì không quét từ ô file, vì kéo ô file là mang file đi)
    public static void Attach(Grid area, Func<DependencyObject, bool> canStart, Func<List<Item>> items)
    {
        var box = new Rectangle
        {
            Fill = new SolidColorBrush(Color.FromArgb(0x26, UI.Clipboard.R, UI.Clipboard.G, UI.Clipboard.B)),
            Stroke = new SolidColorBrush(Color.FromArgb(0xB3, UI.Clipboard.R, UI.Clipboard.G, UI.Clipboard.B)),
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top,
            Visibility = Visibility.Collapsed, IsHitTestVisible = false,
        };
        area.Children.Add(box);
        Point? start = null;
        bool active = false;
        List<Item> list = [];

        area.PreviewMouseLeftButtonDown += (s, e) =>
        {
            // Bấm vào thanh cuộn thì để thanh cuộn làm việc
            if (e.OriginalSource is not DependencyObject d || Inside<ScrollBar>(d) || !canStart(d)) return;
            start = e.GetPosition(area);
            bool add = (Keyboard.Modifiers & (ModifierKeys.Control | ModifierKeys.Shift)) != 0;
            list = items().Select(i => i with { Selected = add && i.Selected }).ToList();
        };
        area.PreviewMouseMove += (s, e) =>
        {
            if (start is not Point a) return;
            if (e.LeftButton != MouseButtonState.Pressed) { End(); return; }
            var r = new Rect(a, e.GetPosition(area));
            if (!active)
            {
                if (r.Width < 3 && r.Height < 3) return;
                active = area.CaptureMouse();
                if (!active) return;
            }
            e.Handled = true;
            r.Intersect(new Rect(area.RenderSize));
            if (r.IsEmpty) return;
            box.Margin = new Thickness(r.X, r.Y, 0, 0);
            (box.Width, box.Height, box.Visibility) = (r.Width, r.Height, Visibility.Visible);
            foreach (var i in list)
                i.Select(i.Selected || i.View.TransformToAncestor(area).TransformBounds(new Rect(i.View.RenderSize)).IntersectsWith(r));
        };
        area.PreviewMouseLeftButtonUp += (s, e) => { if (active) e.Handled = true; End(); };
        area.LostMouseCapture += (s, e) => { if (e.OriginalSource == area) End(); };

        void End()
        {
            bool release = active;
            start = null;
            active = false;
            box.Visibility = Visibility.Collapsed;
            if (release) area.ReleaseMouseCapture();
        }
    }

    public static bool Inside<T>(DependencyObject? d) where T : DependencyObject
    {
        for (; d != null; d = d is Visual ? VisualTreeHelper.GetParent(d) : LogicalTreeHelper.GetParent(d))
            if (d is T) return true;
        return false;
    }
}
