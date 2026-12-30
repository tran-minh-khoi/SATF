using System.IO;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using SATF;

// Kiểm tra các thao tác Edit của bản Windows trên file thật (chạy trên Windows).
int failures = 0;
void Check(bool ok, string msg) { Console.WriteLine((ok ? "PASS " : "FAIL ") + msg); if (!ok) failures++; }

// Tự cập nhật: so phiên bản, đọc dữ liệu release của GitHub
Check(Updater.IsNewer("1.2.1", "1.2.0") && Updater.IsNewer("1.10.0", "1.9.9") && !Updater.IsNewer("1.2.0", "1.2.0") && !Updater.IsNewer("1.2", "1.2.0"), "update: version compare");
const string ReleaseJson = """
{"tag_name":"v1.2.1","html_url":"https://github.com/tran-minh-khoi/SATF/releases/tag/v1.2.1","draft":false,"prerelease":false,
 "assets":[{"name":"SATF-1.2.1.dmg","browser_download_url":"https://github.com/tran-minh-khoi/SATF/releases/download/v1.2.1/SATF-1.2.1.dmg","digest":"sha256:AA"},
           {"name":"SATF-Setup-1.2.1.exe","browser_download_url":"https://github.com/tran-minh-khoi/SATF/releases/download/v1.2.1/SATF-Setup-1.2.1.exe","digest":"sha256:ABCDEF"}]}
""";
Check(Updater.Parse(ReleaseJson) is { Version: "1.2.1", Sha256: "abcdef" } rel && rel.SetupUrl.EndsWith("SATF-Setup-1.2.1.exe"), "update: parse release");
Check(Updater.Parse(ReleaseJson.Replace("https://github.com/tran-minh-khoi/SATF/releases/download/v1.2.1/SATF-Setup", "https://evil.example/SATF-Setup")) == null, "update: reject foreign download link");
Check(Updater.Parse(ReleaseJson.Replace("\"prerelease\":false", "\"prerelease\":true")) == null, "update: skip pre-releases");

var dir = Directory.CreateTempSubdirectory("satf-test").FullName;
var thread = new Thread(() =>
{
    // Ảnh chụp giả 3000x2000 JPG, cờ xoay 6 (chụp dọc), có thông tin máy chụp
    var photo = Path.Combine(dir, "photo.jpg");
    var bmp = new WriteableBitmap(3000, 2000, 96, 96, PixelFormats.Bgr32, null);
    var px = new byte[3000 * 2000 * 4];
    new Random(1).NextBytes(px);   // nhiễu: ảnh nặng, nén mới thấy khác biệt
    bmp.WritePixels(new System.Windows.Int32Rect(0, 0, 3000, 2000), px, 3000 * 4, 0);
    var meta = new BitmapMetadata("jpg");
    meta.SetQuery("/app1/ifd/{ushort=274}", (ushort)6);          // Orientation
    meta.SetQuery("/app1/ifd/{ushort=272}", "TestCam 9000");     // Model
    var enc = new JpegBitmapEncoder { QualityLevel = 95 };
    enc.Frames.Add(BitmapFrame.Create(bmp, null, meta, null));
    using (var fs = File.Create(photo)) enc.Save(fs);
    var png = Path.Combine(dir, "pic.png");
    var penc = new PngBitmapEncoder(); penc.Frames.Add(BitmapFrame.Create(bmp)); using (var fs = File.Create(png)) penc.Save(fs);

    // "app": chỉ mở app. Chạy riêng, vì dồn chung với các bài chuyển đổi bên dưới thì tiến trình lỗi trong ntdll lúc kết thúc.
    if (args is ["app"]) { AppSmoke(photo, png); return; }

    (int W, int H, bool Model) Info(string p)
    {
        using var fs = File.OpenRead(p);
        var f = BitmapDecoder.Create(fs, BitmapCreateOptions.None, BitmapCacheOption.OnLoad).Frames[0];
        bool model = (f.Metadata as BitmapMetadata)?.CameraModel is { Length: > 0 };
        return (f.PixelWidth, f.PixelHeight, model);
    }
    long Size(string p) => new FileInfo(p).Length;
    List<string> Run(string fmt, params string[] files) => RunWith(fmt, 90, 50, files);
    List<string> RunWith(string fmt, int degrees, int percent, params string[] files)
    {
        try { return Converter.ConvertAll(files, fmt, null, files.Distinct().ToDictionary(f => f, _ => fmt == Converter.Resize ? percent : degrees)); }
        catch (Exception ex) { Check(false, $"{fmt} threw: {ex.Message}"); return []; }
    }
    Console.WriteLine($"source {Info(photo)} {Size(photo) / 1000}KB");

    var t = Converter.GetTargetFormats(photo);
    Check(t.Where(Converter.IsEdit).SequenceEqual([Converter.Rotate, Converter.Resize, Converter.Compress, Converter.Shrink, Converter.Clean]), "photo edits: " + string.Join(",", t.Where(Converter.IsEdit)));
    Check(!Converter.GetTargetFormats(png).Contains(Converter.Compress), "png has no Compress");
    Check(Converter.GetTargetFormats(new List<string> { photo, png }).Where(Converter.IsEdit).Take(2).SequenceEqual([Converter.MergePdf, Converter.Stack]), "multi: merge + stack first");

    if (Run(Converter.Rotate, photo) is [var r1]) { var i = Info(r1); Console.WriteLine($"rotate {i}"); Check(i.W == 3000 && i.H == 2000, "rotate applies EXIF then turns 90°"); }
    if (RunWith(Converter.Rotate, 180, 50, photo) is [var r180]) { var i = Info(r180); Check(i.W == 2000 && i.H == 3000, "rotate 180 keeps portrait"); }
    if (RunWith(Converter.Resize, 90, 40, photo) is [var r2])
    {
        var i = Info(r2); Console.WriteLine($"resize {i}");
        Check(i.W == 800 && i.H == 1200, "resize to 40%, portrait kept");
        Check(Converter.ResizedBytes(photo, 40) == Size(r2), "previewed file size equals the saved file");
    }
    Check(Converter.Thumbnail(photo, 200) is { PixelHeight: 200, IsFrozen: true }, "photo thumbnail");
    AppSettings.Current.CompressLevel = CompressLevel.Strong;
    if (Run(Converter.Compress, photo) is [var r3]) Check(Size(r3) < Size(photo), $"compress smaller ({Size(r3) / 1000}KB)");
    AppSettings.Current.TargetSizeKB = 500;
    if (Run(Converter.Shrink, photo) is [var r4]) Check(Size(r4) <= 500_000, $"shrink under 500KB ({Size(r4) / 1000}KB)");
    if (Run(Converter.Shrink, png) is [var r5]) Check(r5.EndsWith(".jpg") && Size(r5) <= 500_000, "png shrinks to jpg");
    if (Run(Converter.Clean, photo) is [var r6]) { var i = Info(r6); Check(!i.Model && i.W == 2000 && i.H == 3000, $"clean removes camera info, keeps upright {i}"); }
    if (Run(Converter.Rotate, png) is [var r7]) Check(r7.EndsWith(".png"), "png stays png");
    if (Run(Converter.Stack, photo, png) is [var r8]) { var i = Info(r8); Check(i.W == 1600, $"stack width 1600 {i}"); }

    // PDF 3 trang -> xoay
    if (Run(Converter.MergePdf, photo, png, photo) is [var pdf])
    {
        Check(Converter.GetTargetFormats(pdf).Where(Converter.IsEdit).SequenceEqual([Converter.SplitPdf, Converter.Rotate]), "pdf edits");
        Check(Converter.Thumbnail(pdf, 200) is { PixelHeight: 200, IsFrozen: true }, "pdf thumbnail, portrait photo stays upright");
        if (RunWith(Converter.Rotate, 270, 50, pdf) is [var rl])
        {
            using var d = PdfSharp.Pdf.IO.PdfReader.Open(rl, PdfSharp.Pdf.IO.PdfDocumentOpenMode.Import);
            Check(d.Pages[2].Rotate == 270, "pdf rotated left");
        }
        if (Run(Converter.Rotate, pdf) is [var rp])
        {
            using var d = PdfSharp.Pdf.IO.PdfReader.Open(rp, PdfSharp.Pdf.IO.PdfDocumentOpenMode.Import);
            Check(d.PageCount == 3 && d.Pages[0].Rotate == 90, "pdf rotated 90, 3 pages");
        }
    }
});
thread.SetApartmentState(ApartmentState.STA);
thread.Start();
thread.Join();
Console.WriteLine(failures == 0 ? "ALL PASS" : $"{failures} FAILED");
return failures == 0 ? 0 : 1;

// Mở app thật: khởi động, khay, cửa sổ xem trước của cả 4 thao tác, bấm Lưu. Ảnh chụp từng cửa sổ nằm trong thư mục screenshots.
void AppSmoke(params string[] files)
{
    long LogSize() => File.Exists(Crash.LogFile) ? new FileInfo(Crash.LogFile).Length : 0;
    long logBefore = LogSize();
    var app = new App();
    app.InitializeComponent();
    app.Startup += (s, e) => app.Dispatcher.BeginInvoke(() =>
    {
        try { Use(app, files); }
        catch (Exception ex) { Check(false, "app: " + ex); }
        app.Shutdown();   // như nút Quit SATF
    });
    Check(app.Run() == 0, "app quits");
    Check(LogSize() == logBefore, "app logged no errors");
    if (LogSize() != logBefore) Console.WriteLine(File.ReadAllText(Crash.LogFile));
}

void Use(App app, string[] files)
{
    void Pump(double seconds, Func<bool>? until = null)
    {
        var end = DateTime.UtcNow.AddSeconds(seconds);
        while (DateTime.UtcNow < end && until?.Invoke() != true)
        {
            var frame = new System.Windows.Threading.DispatcherFrame();
            var timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromMilliseconds(50) };
            timer.Tick += (s, e) => { timer.Stop(); frame.Continue = false; };
            timer.Start();
            System.Windows.Threading.Dispatcher.PushFrame(frame);
        }
    }
    void Shot(System.Windows.Window w, string name)
    {
        Directory.CreateDirectory("screenshots");
        var root = (System.Windows.FrameworkElement)w.Content;
        var shot = new RenderTargetBitmap((int)w.ActualWidth * 2, (int)w.ActualHeight * 2, 192, 192, PixelFormats.Pbgra32);
        shot.Render(root);
        var enc = new PngBitmapEncoder();
        enc.Frames.Add(BitmapFrame.Create(shot));
        using var fs = File.Create(Path.Combine("screenshots", name + ".png"));
        enc.Save(fs);
    }
    static IEnumerable<T> Find<T>(System.Windows.DependencyObject d) where T : System.Windows.DependencyObject
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(d); i++)
        {
            var c = VisualTreeHelper.GetChild(d, i);
            if (c is T t) yield return t;
            foreach (var x in Find<T>(c)) yield return x;
        }
    }
    static void Click(System.Windows.Controls.Button b) => b.RaiseEvent(new System.Windows.RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));

    Pump(2);
    Check(app.ShelfWindow != null, "app starts");
    if (app.ShelfWindow is not { } shelf) return;
    shelf.AddFiles(files);
    shelf.ShowAndActivate();
    Pump(1.5);
    Check(shelf.IsVisible, "shelf opens");
    Check(Find<System.Windows.Controls.Image>(shelf).Count(i => i.Source is BitmapSource b && Math.Max(b.PixelWidth, b.PixelHeight) == 80 && b.PixelWidth != b.PixelHeight) == files.Length, "shelf shows pictures, not icons");
    Shot(shelf, "shelf");
    shelf.Hide();

    foreach (var (format, name) in new[] { (Converter.MergePdf, "merge"), (Converter.Stack, "stack"), (Converter.Rotate, "rotate"), (Converter.Resize, "resize") })
    {
        EditPreviewWindow.Open([.. files], format);
        Pump(2);
        var w = app.Windows.OfType<EditPreviewWindow>().FirstOrDefault();
        Check(w is { IsVisible: true }, name + ": preview opens");
        if (w == null) continue;
        var save = (System.Windows.Controls.Button)w.FindName("SaveButton");
        if (format == Converter.Rotate) Click(Find<System.Windows.Controls.Button>((System.Windows.DependencyObject)w.FindName("TurnButtons")).First());
        if (format == Converter.Resize) Find<System.Windows.Controls.Slider>(w).First().Value = 40;
        Pump(1.5);
        Shot(w, name);
        Check(save.IsEnabled, name + ": save button ready");
        int before = Directory.GetFiles(dir, "*", SearchOption.AllDirectories).Length;
        Click(save);
        Pump(30, () => !w.IsVisible);
        Check(!w.IsVisible && Directory.GetFiles(dir, "*", SearchOption.AllDirectories).Length > before, name + ": saves a new file, then closes");
        if (w.IsVisible) w.Close();
    }
    Pump(1);
}
