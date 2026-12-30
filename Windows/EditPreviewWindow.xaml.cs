using System.IO;
using System.Threading;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Brushes = System.Windows.Media.Brushes;
using Image = System.Windows.Controls.Image;
using Orientation = System.Windows.Controls.Orientation;

namespace SATF;

/// Cửa sổ xem trước khi gộp PDF, ghép dọc (sắp xếp, thêm, bỏ file), xoay (chọn chiều) và thu nhỏ (chọn %). Cùng kiểu với khay, giống bản Mac.
public partial class EditPreviewWindow : Window
{
    private record Row(string File, Border View, TextBlock Number, Button Up, Button Down);

    private static EditPreviewWindow? _open;

    private readonly List<string> _files;
    private readonly string _format;
    private readonly Dictionary<string, (Image Image, FrameworkElement Spinner)> _images = [];
    private readonly CancellationTokenSource _closed = new();

    // Gộp PDF, ghép dọc
    private bool Combines => Converter.Combines(_format);
    private const double RowHeight = 58;   // cả khoảng cách giữa các dòng
    private readonly List<Row> _rows = [];
    private readonly StackPanel _rowsPanel = new();
    private Row? _dragging;

    // Xoay, thu nhỏ: nút và thanh trượt chỉ áp dụng cho file đang chọn. Mới mở: chọn hết.
    private class Tile
    {
        public required string File;
        public required Border View;
        public required TextBlock Detail;
        public bool Selected = true;
        /// Góc đang hiện, cộng dồn (có thể âm hoặc quá 360) để hình xoay đúng chiều vừa bấm
        public int Angle;
        /// Giảm bao nhiêu %
        public int Reduce;
        public int Degrees => ((Angle % 360) + 360) % 360;
        public int Percent => 100 - Reduce;
    }
    private readonly List<Tile> _tiles = [];
    /// Ô cuối cùng được bấm, làm mốc cho Shift-bấm
    private Tile? _anchor;
    private bool _saving;

    private readonly Slider _slider = new() { Minimum = 0, Maximum = 95, TickFrequency = 1, IsSnapToTickEnabled = true, SmallChange = 1, LargeChange = 10 };
    /// Đang đưa thanh trượt về mức của file vừa chọn, không phải người dùng kéo
    private bool _syncing;
    private readonly Dictionary<string, (int Percent, long Bytes)> _measured = [];
    private readonly TextBlock _reduceText = new() { Foreground = Brushes.White, FontWeight = FontWeights.SemiBold };
    private readonly TextBlock _leftText = new() { Foreground = new SolidColorBrush(UI.Clipboard), FontWeight = FontWeights.SemiBold };
    private readonly TextBlock _bytesText = new() { Foreground = UI.Secondary };
    private readonly FrameworkElement _bytesSpinner = UI.Spinner(12, UI.Clipboard);
    private readonly DispatcherTimer _measureDelay = new() { Interval = TimeSpan.FromMilliseconds(300) };
    private CancellationTokenSource _measuring = new();

    /// Chỉ có một cửa sổ: thả file mới thì thay cho lần đang chọn dở
    public static void Open(List<string> files, string format)
    {
        _open?.Close();
        var w = new EditPreviewWindow(files, format);
        _open = w;
        w.Closed += (s, e) => { if (_open == w) _open = null; };
        w.Show();
        w.Activate();
    }

    private EditPreviewWindow(List<string> files, string format)
    {
        _files = files;
        _format = format;
        InitializeComponent();
        Title = TitleText.Text = Converter.Label(format);
        TitleIcon.Text = format switch { Converter.MergePdf => "\uE8F1", Converter.Stack => "\uE8A9", Converter.Rotate => "\uE7AD", _ => "\uE73F" };
        CountText.Text = files.Count.ToString();
        Icon = UI.AppIcon;
        CloseButton.ToolTip = L("Cancel (Esc)", "Huỷ (Esc)");
        AutomationProperties.SetName(CloseButton, L("Cancel", "Huỷ"));
        CloseButton.Click += (s, e) => Close();
        TitleBar.MouseLeftButtonDown += (s, e) => { if (e.ButtonState == MouseButtonState.Pressed) DragMove(); };

        SaveButton.Click += (s, e) => Save();
        if (format == Converter.Rotate) AddTurnButtons();
        if (format == Converter.Resize) Controls.Content = ResizeControls();
        Scroll.Content = Combines ? MergeList() : Grid();
        PreviewKeyDown += (s, e) =>
        {
            if (e.Key != Key.A || Keyboard.Modifiers != ModifierKeys.Control || _saving) return;
            foreach (var t in _tiles) t.Selected = true;
            Refresh();
            e.Handled = true;
        };
        Refresh();
        // Đang kéo một dòng tới sát mép trên / dưới thì cuộn theo
        Scroll.PreviewDragOver += (s, e) =>
        {
            double y = e.GetPosition(Scroll).Y;
            if (y < 30) Scroll.LineUp(); else if (y > Scroll.ActualHeight - 30) Scroll.LineDown();
        };

        Closed += (s, e) => { _closed.Cancel(); _measuring.Cancel(); _measureDelay.Stop(); };
        LoadThumbnails();
    }

    /// File sẽ lưu: chỉ những file đã xoay / đã giảm (gộp thì lấy hết)
    private List<Tile> Changed => _tiles.Where(t => _format == Converter.Rotate ? t.Degrees != 0 : t.Reduce != 0).ToList();

    /// Giữ cửa sổ mở và hiện "Đang lưu…" tới khi xong; lỗi thì vẫn còn nguyên lựa chọn để thử lại
    private void Save()
    {
        bool merge = Combines;
        var files = merge ? _rows.Select(r => r.File).ToList() : Changed.Select(t => t.File).ToList();
        var amounts = merge ? null : Changed.ToDictionary(t => t.File, t => _format == Converter.Rotate ? t.Degrees : t.Percent);
        _saving = true;
        Refresh();
        Conversion.Run(files, _format, slowAfter: null, amounts: amounts, onFinish: ok =>
        {
            _saving = false;
            if (_closed.IsCancellationRequested) return;   // người dùng đã đóng cửa sổ trong lúc chờ
            if (ok) Close(); else Refresh();
        });
    }

    /// Vẽ lại mọi thứ phụ thuộc vào file đang chọn, góc / % và trạng thái đang lưu
    private void Refresh()
    {
        bool merge = Combines, single = _files.Count == 1;
        int selected = _tiles.Count(t => t.Selected);
        foreach (var t in _tiles)
        {
            bool on = t.Selected && !single;
            t.View.Background = new SolidColorBrush(on ? Color.FromArgb(0x38, UI.Clipboard.R, UI.Clipboard.G, UI.Clipboard.B) : Colors.Transparent);
            t.View.BorderBrush = new SolidColorBrush(on ? Color.FromArgb(0xB3, UI.Clipboard.R, UI.Clipboard.G, UI.Clipboard.B) : Colors.Transparent);
            AutomationProperties.SetItemStatus(t.View, on ? L("Selected", "Đang chọn") : "");
            if (_format == Converter.Rotate) t.Detail.Text = $"{t.Degrees}°";
            else t.Detail.Text = t.Reduce == 0 ? L("Unchanged", "Giữ nguyên") : $"−{t.Reduce}%";
        }

        int reduce = _tiles.FirstOrDefault(t => t.Selected)?.Reduce ?? 0;
        _syncing = true;
        _slider.Value = reduce;
        _syncing = false;
        _reduceText.Text = L($"Reduce by {reduce}%", $"Giảm {reduce}%");
        _leftText.Text = L($"{100 - reduce}% left", $"Còn {100 - reduce}%");

        Body.IsEnabled = !_saving;
        Body.Opacity = _saving ? 0.5 : 1;
        Controls.IsEnabled = TurnButtons.IsEnabled = !_saving && selected > 0;
        Controls.Opacity = Controls.IsEnabled ? 1 : 0.4;
        if (merge) CountText.Text = _rows.Count.ToString();
        EmptyText.Text = L("Drop files here", "Kéo file vào đây");
        EmptyText.Visibility = merge && _rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        SaveButton.IsEnabled = !_saving && (merge ? _rows.Count > 1 : Changed.Count > 0);
        if (_saving)
        {
            var busy = new StackPanel { Orientation = Orientation.Horizontal };
            busy.Children.Add(UI.Spinner(14, Colors.White));
            busy.Children.Add(new TextBlock { Text = L("Saving…", "Đang lưu…"), Margin = new Thickness(7, 0, 0, 0) });
            SaveButton.Content = busy;
        }
        else SaveButton.Content = _format == Converter.MergePdf ? L("Merge", "Gộp") : merge ? L("Stack", "Ghép") : L("Save a copy", "Lưu bản mới");

        HintText.Text = _saving ? L("Working…", "Đang xử lý…")
            : merge ? L("Drag to reorder · drop more files to add", "Kéo để sắp xếp · thả thêm file vào đây")
            : !single ? L($"{selected}/{_files.Count} selected · drag or Ctrl-click to pick", $"Đã chọn {selected}/{_files.Count} · kéo hoặc Ctrl-bấm để chọn")
            : _format == Converter.Rotate && Converter.IsPdf(_files[0]) ? L("Every PDF page is turned", "Mọi trang PDF đều được xoay")
            : L("The original stays unchanged", "File gốc giữ nguyên");
    }

    // MARK: - Hình xem trước

    /// Icon mờ + vòng xoay, tải xong thì thay bằng hình thật
    private FrameworkElement Thumbnail(string file, double side)
    {
        var img = new Image { Source = UI.FileIcon(file), Width = side, Height = side, Opacity = 0.3, RenderTransformOrigin = new Point(0.5, 0.5), RenderTransform = new RotateTransform() };
        RenderOptions.SetBitmapScalingMode(img, BitmapScalingMode.HighQuality);
        var spinner = UI.Spinner(18, UI.Clipboard);
        spinner.HorizontalAlignment = HorizontalAlignment.Center;
        spinner.VerticalAlignment = VerticalAlignment.Center;
        var box = new Grid { Width = side, Height = side };
        box.Children.Add(img);
        box.Children.Add(spinner);
        _images[file] = (img, spinner);
        return box;
    }

    private void LoadThumbnails(string? only = null)
    {
        var jobs = _images.Where(p => only == null || p.Key == only).Select(p => (File: p.Key, p.Value.Image, p.Value.Spinner, Pixels: (int)p.Value.Image.Width * 2)).ToList();
        var token = _closed.Token;
        RunSta(() =>
        {
            foreach (var (file, image, spinner, pixels) in jobs)
            {
                if (token.IsCancellationRequested) return;
                // Không đọc được (file hỏng, khoá mật khẩu): giữ icon, lúc lưu sẽ báo lỗi rõ
                BitmapSource? bmp = null;
                try { bmp = Converter.Thumbnail(file, pixels); } catch (Exception ex) { Crash.Log(ex); }
                Dispatcher.BeginInvoke(() =>
                {
                    if (bmp != null) image.Source = bmp;
                    image.Opacity = 1;
                    spinner.Visibility = Visibility.Collapsed;
                });
            }
        });
    }

    internal static void RunSta(Action work)
    {
        var thread = new Thread(() => work()) { IsBackground = true };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
    }

    // MARK: - Gộp PDF, ghép dọc

    private FrameworkElement MergeList()
    {
        foreach (var file in _files) AddRow(file);
        _rowsPanel.AllowDrop = true;
        _rowsPanel.Background = Brushes.Transparent;
        // Đổi chỗ ngay khi rê qua. Tính theo vị trí con trỏ (không theo dòng nằm dưới) vì các dòng đang trượt.
        _rowsPanel.DragOver += (s, e) =>
        {
            if (_dragging == null) return;   // file từ ngoài: để Body xử lý
            e.Effects = DragDropEffects.Move;
            e.Handled = true;
            int to = Math.Clamp((int)(e.GetPosition(_rowsPanel).Y / RowHeight), 0, _rows.Count - 1);
            if (to != _rows.IndexOf(_dragging)) Move(_dragging, to);
        };

        // Kéo thêm file từ ngoài vào
        Body.AllowDrop = true;
        bool Accepts(DragEventArgs e) => _dragging == null && e.Data.GetDataPresent(DataFormats.FileDrop);
        void Highlight(bool on)
        {
            DropBorder.Stroke = new SolidColorBrush(on ? UI.Clipboard : Color.FromArgb(0x55, 0xFF, 0xFF, 0xFF));
            DropZone.Background = new SolidColorBrush(on ? Color.FromArgb(0x1E, UI.Clipboard.R, UI.Clipboard.G, UI.Clipboard.B) : Color.FromArgb(0x08, 0xFF, 0xFF, 0xFF));
        }
        Body.DragOver += (s, e) => { e.Effects = Accepts(e) ? DragDropEffects.Copy : DragDropEffects.None; Highlight(Accepts(e)); e.Handled = true; };
        Body.DragLeave += (s, e) => Highlight(false);
        Body.Drop += (s, e) =>
        {
            Highlight(false);
            if (!Accepts(e) || e.Data.GetData(DataFormats.FileDrop) is not string[] files) return;
            foreach (var f in files)
            {
                if (!Converter.CanCombine(f, _format)) { System.Media.SystemSounds.Beep.Play(); continue; }
                if (_rows.Any(r => r.File.Equals(f, StringComparison.OrdinalIgnoreCase))) continue;
                AddRow(f);
                LoadThumbnails(f);
            }
            Refresh();
            Scroll.ScrollToEnd();
        };
        Renumber();
        return _rowsPanel;
    }

    private void AddRow(string file)
    {
        var number = new TextBlock { Width = 20, FontSize = 11, FontWeight = FontWeights.Bold, Foreground = new SolidColorBrush(UI.Clipboard), VerticalAlignment = VerticalAlignment.Center };
        var up = IconButton("\uE70E", L("Move up", "Đưa lên"));
        var down = IconButton("\uE70D", L("Move down", "Đưa xuống"));
        var remove = IconButton("\uE711", L("Remove from the list", "Bỏ khỏi danh sách"));
        var line = new DockPanel();
        foreach (var b in new[] { remove, down, up }) { DockPanel.SetDock(b, Dock.Right); line.Children.Add(b); }
        line.Children.Add(number);
        line.Children.Add(Thumbnail(file, 42));
        line.Children.Add(new TextBlock { Text = Path.GetFileName(file), ToolTip = file, FontSize = 11, Foreground = Brushes.White, TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(8, 0, 4, 0), VerticalAlignment = VerticalAlignment.Center });

        var view = new Border
        {
            Child = line, Height = RowHeight - 4, Padding = new Thickness(6, 4, 4, 4), Margin = new Thickness(3, 2, 3, 2), RenderTransform = new TranslateTransform(),
            CornerRadius = new CornerRadius(8), Background = new SolidColorBrush(Color.FromArgb(0x10, 0xFF, 0xFF, 0xFF)), Cursor = System.Windows.Input.Cursors.SizeNS,
        };
        var row = new Row(file, view, number, up, down);
        up.Click += (s, e) => { Move(row, _rows.IndexOf(row) - 1); (up.IsEnabled ? up : down).Focus(); };
        down.Click += (s, e) => { Move(row, _rows.IndexOf(row) + 1); (down.IsEnabled ? down : up).Focus(); };
        remove.Click += (s, e) =>
        {
            Reorder(() => { _rows.Remove(row); _rowsPanel.Children.Remove(view); });
            _images.Remove(file);
            Refresh();
        };

        Point? start = null;
        view.MouseLeftButtonDown += (s, e) => start = e.GetPosition(this);
        view.MouseLeftButtonUp += (s, e) => start = null;
        view.MouseMove += (s, e) =>
        {
            if (start is not Point p || e.LeftButton != MouseButtonState.Pressed) { start = null; return; }
            if (Math.Abs(e.GetPosition(this).Y - p.Y) < SystemParameters.MinimumVerticalDragDistance) return;
            start = null;
            _dragging = row;
            view.Opacity = 0.5;
            try { DragDrop.DoDragDrop(_rowsPanel, new DataObject("SATF.Row", file), DragDropEffects.Move); }
            finally { _dragging = null; view.Opacity = 1; }
        };

        _rows.Add(row);
        _rowsPanel.Children.Add(view);
        view.BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(180)) { FillBehavior = FillBehavior.Stop });
        Renumber();
    }

    private void Move(Row row, int to) => Reorder(() =>
    {
        _rows.Remove(row);
        _rows.Insert(to, row);
        _rowsPanel.Children.Remove(row.View);
        _rowsPanel.Children.Insert(to, row.View);
    });

    /// Đổi danh sách rồi cho từng dòng trượt từ chỗ cũ sang chỗ mới
    private void Reorder(Action change)
    {
        var old = _rows.Select((r, i) => (r, Y: i * RowHeight + ((TranslateTransform)r.View.RenderTransform).Y)).ToDictionary(p => p.r, p => p.Y);
        change();
        for (int i = 0; i < _rows.Count; i++)
        {
            double from = old[_rows[i]] - i * RowHeight;
            if (from != 0)
                ((TranslateTransform)_rows[i].View.RenderTransform).BeginAnimation(TranslateTransform.YProperty,
                    new DoubleAnimation(from, 0, TimeSpan.FromMilliseconds(200)) { EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut } });
        }
        Renumber();
    }

    private void Renumber()
    {
        for (int i = 0; i < _rows.Count; i++)
        {
            _rows[i].Number.Text = $"{i + 1}";
            _rows[i].Up.IsEnabled = i > 0;
            _rows[i].Down.IsEnabled = i < _rows.Count - 1;
        }
    }

    // MARK: - Xoay, thu nhỏ

    private FrameworkElement Grid()
    {
        bool single = _files.Count == 1;
        double side = single ? 150 : 60;
        var panel = new WrapPanel { HorizontalAlignment = single ? HorizontalAlignment.Center : HorizontalAlignment.Left };
        foreach (var file in _files)
        {
            var detail = Caption("");
            detail.Foreground = UI.Secondary;
            detail.TextTrimming = TextTrimming.None;
            detail.Margin = new Thickness(0, 1, 0, 0);
            var cell = new StackPanel();
            cell.Children.Add(Thumbnail(file, side));
            cell.Children.Add(Caption(Path.GetFileName(file)));
            cell.Children.Add(detail);
            // Ô file cùng kiểu với khay
            var view = new Border { Child = cell, Width = single ? 220 : 82, Margin = new Thickness(3), Padding = new Thickness(3, 6, 3, 5), CornerRadius = new CornerRadius(9), BorderThickness = new Thickness(1.5), Focusable = !single };
            AutomationProperties.SetName(view, Path.GetFileName(file));
            var tile = new Tile { File = file, View = view, Detail = detail };
            if (!single)
            {
                view.MouseLeftButtonDown += (s, e) => { Click(tile, Keyboard.Modifiers); e.Handled = true; };
                view.KeyDown += (s, e) => { if (e.Key == Key.Space) { Click(tile, ModifierKeys.Control); e.Handled = true; } };
            }
            _tiles.Add(tile);
            panel.Children.Add(view);
        }
        // Bấm vào chỗ trống để bỏ chọn
        if (!single)
        {
            Scroll.MouseLeftButtonDown += (s, e) => { foreach (var t in _tiles) t.Selected = false; Refresh(); };
            Marquee.Attach(Body, _ => true, () => _tiles.Select(t => new Marquee.Item(t.View, t.Selected, on =>
            {
                if (t.Selected == on) return;
                t.Selected = on;
                Refresh();
            })).ToList());
        }
        Scroll.Background = Brushes.Transparent;
        return panel;
    }

    /// Bấm: chọn riêng ô đó. Ctrl: thêm/bỏ. Shift: chọn cả đoạn từ ô bấm trước.
    private void Click(Tile tile, ModifierKeys keys)
    {
        if (keys.HasFlag(ModifierKeys.Control)) tile.Selected = !tile.Selected;
        else if (keys.HasFlag(ModifierKeys.Shift) && _anchor != null)
        {
            int i = _tiles.IndexOf(_anchor), j = _tiles.IndexOf(tile);
            for (int k = Math.Min(i, j); k <= Math.Max(i, j); k++) _tiles[k].Selected = true;
        }
        else foreach (var t in _tiles) t.Selected = t == tile;
        _anchor = tile;
        Refresh();
    }

    private void AddTurnButtons()
    {
        foreach (var (label, name, turn) in new[] { ("↺", L("Turn left 90°", "Xoay trái 90°"), -90), ("180°", L("Turn 180°", "Xoay 180°"), 180), ("↻", L("Turn right 90°", "Xoay phải 90°"), 90) })
        {
            var b = new Button { Content = label, ToolTip = name, Style = (Style)FindResource("RoundButton"), Tag = new SolidColorBrush(UI.Clipboard), FontFamily = new("Segoe UI Symbol, Segoe UI"), FontSize = turn == 180 ? 11 : 17 };
            AutomationProperties.SetName(b, name);
            b.Click += (s, e) =>
            {
                foreach (var t in _tiles.Where(t => t.Selected))
                {
                    t.Angle += turn;
                    ((RotateTransform)_images[t.File].Image.RenderTransform).BeginAnimation(RotateTransform.AngleProperty, new DoubleAnimation(t.Angle, TimeSpan.FromMilliseconds(250)));
                }
                Refresh();
            };
            TurnButtons.Children.Add(b);
        }
    }

    private FrameworkElement ResizeControls()
    {
        _slider.Style = (Style)FindResource("ColorSlider");
        AutomationProperties.SetName(_slider, L("Reduce by", "Giảm"));
        _slider.ValueChanged += (s, e) =>
        {
            if (_syncing) return;
            foreach (var t in _tiles.Where(t => t.Selected)) t.Reduce = (int)Math.Round(_slider.Value);
            Refresh();
            StartMeasure();
        };
        _measureDelay.Tick += (s, e) => { _measureDelay.Stop(); Measure(); };
        _bytesText.Text = Bytes(OldBytes);
        _bytesSpinner.Visibility = Visibility.Collapsed;
        _bytesSpinner.Margin = new Thickness(5, 0, 0, 0);

        var bytes = new StackPanel { Orientation = Orientation.Horizontal };
        bytes.Children.Add(_bytesText);
        bytes.Children.Add(_bytesSpinner);
        var panel = new StackPanel();
        panel.Children.Add(Split(_reduceText, _leftText));
        panel.Children.Add(_slider);
        panel.Children.Add(Split(new TextBlock { Text = L("File size", "Dung lượng"), Foreground = UI.Secondary }, bytes));
        return panel;
    }

    private long OldBytes => _files.Sum(FileBytes);
    private static long FileBytes(string f) => File.Exists(f) ? new FileInfo(f).Length : 0;

    private void StartMeasure()
    {
        _bytesText.Text = $"{Bytes(OldBytes)} →";
        _bytesSpinner.Visibility = Visibility.Visible;
        _measuring.Cancel();   // còn đang kéo thì bỏ lần tính cũ
        _measureDelay.Stop();
        _measureDelay.Start();
    }

    /// Nén thử để biết dung lượng thật
    private void Measure()
    {
        _measuring = new();
        var token = _measuring.Token;
        var jobs = _tiles.Select(t => (t.File, t.Percent)).ToList();
        RunSta(() =>
        {
            long total = 0;
            foreach (var (file, percent) in jobs)
            {
                if (token.IsCancellationRequested) return;
                if (percent == 100) { total += FileBytes(file); continue; }
                lock (_measured) if (_measured.TryGetValue(file, out var m) && m.Percent == percent) { total += m.Bytes; continue; }
                long size;
                // Không đọc được ảnh thì tính như giữ nguyên, lúc lưu sẽ báo lỗi rõ
                try { size = Converter.ResizedBytes(file, percent); } catch (Exception ex) { Crash.Log(ex); size = FileBytes(file); }
                lock (_measured) _measured[file] = (percent, size);
                total += size;
            }
            Dispatcher.BeginInvoke(() =>
            {
                if (token.IsCancellationRequested) return;
                _bytesText.Text = $"{Bytes(OldBytes)} → {Bytes(total)}";
                _bytesSpinner.Visibility = Visibility.Collapsed;
            });
        });
    }

    // MARK: - Khối giao diện

    private static string Bytes(long n) => n >= 1_000_000 ? $"{n / 1e6:0.0} MB" : $"{Math.Max(1, n / 1000)} KB";

    private static TextBlock Caption(string text) => new()
    {
        Text = text, ToolTip = text == "" ? null : text, FontSize = 10.5, Foreground = Brushes.White, TextAlignment = TextAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(0, 4, 0, 0),
    };

    private Button IconButton(string glyph, string name)
    {
        var b = new Button { Content = glyph, Style = (Style)FindResource("IconButton"), ToolTip = name };
        AutomationProperties.SetName(b, name);
        return b;
    }

    private static FrameworkElement Split(FrameworkElement left, FrameworkElement right)
    {
        var dock = new DockPanel { Margin = new Thickness(0, 0, 0, 4) };
        DockPanel.SetDock(right, Dock.Right);
        left.VerticalAlignment = right.VerticalAlignment = VerticalAlignment.Center;
        dock.Children.Add(right);
        dock.Children.Add(left);
        return dock;
    }
}
