// Kiểm tra các thao tác Edit. Chạy: scripts/test-mac.sh
import AppKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
let logo = URL(fileURLWithPath: CommandLine.arguments[2])

// Ảnh chụp giả: 3000x2000 JPG có GPS + EXIF, hướng xoay 6 (chụp dọc)
func makePhoto(_ url: URL) {
    let w = 3000, h = 2000
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for i in 0..<60 { ctx.setFillColor(CGColor(red: CGFloat(i%7)/7, green: CGFloat(i%5)/5, blue: CGFloat(i%3)/3, alpha: 1)); ctx.fill(CGRect(x: (i*97)%w, y: (i*53)%h, width: 400, height: 300)) }
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    let props: [CFString: Any] = [kCGImagePropertyOrientation: 6, kCGImageDestinationLossyCompressionQuality: 0.95,
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 10.77, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 106.7, kCGImagePropertyGPSLongitudeRef: "E"],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret camera"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "TestCam 9000"]]
    CGImageDestinationAddImage(dest, ctx.makeImage()!, props as CFDictionary)
    CGImageDestinationFinalize(dest)
}
func info(_ url: URL) -> String {
    let s = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as! [CFString: Any]
    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    let gps = p[kCGImagePropertyGPSDictionary] != nil, model = (p[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] != nil
    return "\(p[kCGImagePropertyPixelWidth]!)x\(p[kCGImagePropertyPixelHeight]!) orient=\(p[kCGImagePropertyOrientation] ?? 1) gps=\(gps) model=\(model) \(size/1000)KB"
}
var failures = 0
func check(_ ok: Bool, _ msg: String) { print((ok ? "PASS " : "FAIL ") + msg); if !ok { failures += 1 } }

// Tự cập nhật: so phiên bản, đọc dữ liệu release của GitHub
check(Updater.isNewer("1.2.1", than: "1.2.0") && Updater.isNewer("1.10.0", than: "1.9.9") && !Updater.isNewer("1.2.0", than: "1.2.0") && !Updater.isNewer("1.2", than: "1.2.0"), "update: version compare")
let releaseJSON = """
{"tag_name":"v1.2.1","html_url":"https://github.com/tran-minh-khoi/SATF/releases/tag/v1.2.1","draft":false,"prerelease":false,
 "assets":[{"name":"SATF-1.2.1.dmg","browser_download_url":"https://github.com/tran-minh-khoi/SATF/releases/download/v1.2.1/SATF-1.2.1.dmg","digest":"sha256:ABCDEF"}]}
"""
let parsed = Updater.parse(Data(releaseJSON.utf8))
check(parsed?.version == "1.2.1" && parsed?.sha256 == "abcdef" && parsed?.dmgURL.lastPathComponent == "SATF-1.2.1.dmg", "update: parse release")
check(Updater.parse(Data(releaseJSON.replacingOccurrences(of: "https://github.com/tran-minh-khoi/SATF/releases/download/v1.2.1/", with: "https://evil.example/").utf8)) == nil, "update: reject foreign download link")

let photo = dir.appendingPathComponent("photo.jpg"); makePhoto(photo)
print("source:", info(photo))
let png = dir.appendingPathComponent("logo.png"); try! FileManager.default.copyItem(at: logo, to: png)

// Nhóm Convert/Edit
let t = Converter.targets(for: photo)
check(t.filter(\.isEdit) == [.rotate, .resize, .compress, .shrink, .stripMetadata], "photo edits \(t.filter(\.isEdit))")
check(Converter.targets(for: png).filter(\.isEdit) == [.rotate, .resize, .shrink, .stripMetadata], "png has no Compress")
check(Converter.targets(for: [photo, png]).filter(\.isEdit).prefix(2) == [.mergePDF, .longImage], "multi: merge + stack first")

// Thứ tự Convert: hay dùng trước, ZIP luôn trong 5 ô đầu (không bị giấu sau "Thêm")
func convertTargets(_ name: String) -> [Format] { Converter.targets(for: dir.appendingPathComponent(name)).filter { !$0.isEdit } }
check(Array(convertTargets("a.jpg").prefix(3)) == [.png, .pdf, .webp], "jpg → png, pdf, webp first: \(convertTargets("a.jpg"))")
check(convertTargets("a.png").first == .jpg, "png → jpg first")
check(convertTargets("a.heic").first == .jpg, "heic → jpg first")
check(convertTargets("a.xlsx") == [.pdf, .csv, .png, .jpg, .zip], "xlsx order: \(convertTargets("a.xlsx"))")
check(convertTargets("a.doc").first == .docx && convertTargets("a.docx").first == .pdf, "word order")
check(convertTargets("a.mov").prefix(2) == [.mp4, .m4a], "mov → mp4, m4a")
for name in ["a.jpg", "a.png", "a.heic", "a.webp", "a.pdf", "a.docx", "a.txt", "a.xlsx", "a.pptx", "a.mov", "a.mp3"] {
    check((convertTargets(name).firstIndex(of: .zip) ?? 99) < 5, "\(name): zip in first 5 slots \(convertTargets(name))")
}
check(Converter.targets(for: [photo, png]).filter { !$0.isEdit }.first == .zip, "multi: zip first in Convert")

func run(_ f: Format, _ src: URL) -> [URL] { do { return try Converter.convert(src, to: f) } catch { check(false, "\(f) threw: \(error.localizedDescription)"); return [] } }

// Xoay: ảnh gốc hiển thị 2000x3000 (orient 6) -> xoay -> 3000x2000, orient 1
if let r = run(.rotate, photo).first { let i = info(r); print("rotate:", i); check(i.hasPrefix("3000x2000 orient=1"), "rotate bakes orientation and turns") }
Settings.shared.resizeEdge = 1920
if let r = run(.resize, photo).first { let i = info(r); print("resize:", i); check(i.hasPrefix("1280x1920"), "resize long side 1920 keeping portrait") }
Settings.shared.compressLevel = .strong
if let r = run(.compress, photo).first { print("compress:", info(r)); check(info(r).contains("gps=false"), "compress drops GPS") }
Settings.shared.targetSizeKB = 200
if let r = run(.shrink, photo).first { let kb = (try! r.resourceValues(forKeys: [.fileSizeKey]).fileSize!); print("shrink:", info(r)); check(kb <= 200_000, "shrink under 200KB") }
if let r = run(.shrink, png).first { print("shrink png:", r.lastPathComponent, info(r)); check(r.pathExtension == "jpg", "png shrinks to jpg") }
if let r = run(.stripMetadata, photo).first { let i = info(r); print("strip:", i); check(i.contains("orient=6 gps=false model=false"), "strip keeps orientation, removes GPS+camera") }
if let r = run(.rotate, png).first { print("rotate png:", info(r)); check(r.pathExtension == "png", "png stays png") }

// Ghép dọc: giữ đúng định dạng gốc
do { let r = try Converter.process([photo, png], .longImage).first!; print("stack:", r.lastPathComponent, info(r)); check(r.pathExtension == "jpg", "stack mixed keeps first ext jpg") } catch { check(false, "stack \(error)") }
do { let r = try Converter.process([png, png], .longImage).first!; check(r.pathExtension == "png", "stack pngs stays png") } catch { check(false, "stack png \(error)") }
if let bmp = run(.bmp, png).first {
    do { let r = try Converter.process([bmp, bmp], .longImage).first!; check(r.pathExtension == "bmp", "stack bmps stays bmp") } catch { check(false, "stack bmp \(error)") }
}

// PDF: tạo PDF 3 trang, xoay, và đổi sang PNG (gộp 1 ảnh vs tách từng trang)
let pdfURL = dir.appendingPathComponent("doc.pdf")
let doc = PDFDocument(); for i in 0..<3 { doc.insert(PDFPage(image: NSImage(contentsOf: png)!)!, at: i) }; doc.write(to: pdfURL)
check(Converter.targets(for: pdfURL).filter(\.isEdit) == [.splitPDF, .rotate], "pdf edits")
if let r = run(.rotate, pdfURL).first { let d = PDFDocument(url: r)!; check(d.pageCount == 3 && d.page(at: 0)!.rotation == 90, "pdf rotated 90, 3 pages") }
Settings.shared.mergePdfToImage = true
let mergedPngs = run(.png, pdfURL)
check(mergedPngs.count == 1 && mergedPngs[0].pathExtension == "png", "pdf -> png merges 3 pages into 1 png")
Settings.shared.mergePdfToImage = false
let splitPngs = run(.png, pdfURL)
check(splitPngs.count == 3, "pdf -> png with mergePdfToImage=false outputs 3 pngs")
Settings.shared.mergePdfToImage = true
print(failures == 0 ? "ALL PASS" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1)
