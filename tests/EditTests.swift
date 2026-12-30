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

func run(_ f: Format, _ src: URL, degrees: Int = 90, percent: Int = 50) -> [URL] { do { return try Converter.convert(src, to: f, degrees: degrees, percent: percent) } catch { check(false, "\(f) threw: \(error.localizedDescription)"); return [] } }

// Xoay: ảnh gốc hiển thị 2000x3000 (orient 6) -> xoay -> 3000x2000, orient 1
if let r = run(.rotate, photo).first { let i = info(r); print("rotate:", i); check(i.hasPrefix("3000x2000 orient=1"), "rotate bakes orientation and turns") }
if let r = run(.rotate, photo, degrees: 180).first { check(info(r).hasPrefix("2000x3000 orient=1"), "rotate 180 keeps portrait") }
if let r = run(.resize, photo, percent: 40).first {
    let i = info(r); print("resize:", i)
    check(i.hasPrefix("800x1200"), "resize to 40% keeping portrait")
    check(Converter.pixelSize(photo) == CGSize(width: 2000, height: 3000), "preview shows portrait size")
    check(Converter.resizedBytes(photo, percent: 40) == Converter.fileSize(r), "previewed file size equals the saved file")
}
// Chiều xoay: góc trên-trái đỏ, xoay trái (270°) thì xuống góc dưới-trái
let corner = dir.appendingPathComponent("corner.png")
let cctx = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
cctx.setFillColor(CGColor(gray: 1, alpha: 1)); cctx.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
cctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); cctx.fill(CGRect(x: 0, y: 10, width: 10, height: 10))
try! NSBitmapImageRep(cgImage: cctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: corner)
if let r = run(.rotate, corner, degrees: 270).first, let rep = NSBitmapImageRep(data: try! Data(contentsOf: r)) {
    check(rep.pixelsWide == 20 && rep.pixelsHigh == 40 && rep.colorAt(x: 2, y: 37)!.greenComponent < 0.5 && rep.colorAt(x: 2, y: 2)!.greenComponent > 0.5, "rotate 270 turns left")
}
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
if let r = run(.rotate, pdfURL, degrees: 270).first { check(PDFDocument(url: r)!.page(at: 2)!.rotation == 270, "pdf rotated left") }
// Gộp theo đúng thứ tự đã sắp trong cửa sổ xem trước
let model = EditPreviewModel(files: [pdfURL, corner], format: .mergePDF)
model.move(1, by: -1); model.move(0, by: -1)
check(model.add(dir.appendingPathComponent("a.docx")) && model.files.count == 3 && !model.add(dir.appendingPathComponent("a.mp3")) && model.add(corner) && model.files.count == 3, "add to merge: right kinds, no duplicates")
model.files.removeLast()
let stackModel = EditPreviewModel(files: [photo], format: .longImage)
check(stackModel.output.isEmpty && !stackModel.add(pdfURL) && stackModel.add(corner) && stackModel.output == [photo, corner], "stack takes images only, needs two")
do { let r = try Converter.process(model.files, .mergePDF).first!; let d = PDFDocument(url: r)!; check(r.lastPathComponent.hasPrefix("corner") && d.pageCount == 4 && d.page(at: 0)!.bounds(for: .mediaBox).width < 50, "merge follows the new order") } catch { check(false, "merge \(error)") }
// Xoay / thu nhỏ: mới mở thì chọn hết; chọn riêng thì chỉ file đó đổi, và chỉ file đã đổi mới được lưu
let rot = EditPreviewModel(files: [photo, corner, pdfURL], format: .rotate)
check(rot.selection.count == 3 && rot.output.isEmpty, "all selected, nothing to save yet")
rot.rotate(by: -90); check(rot.files.allSatisfy { rot.degrees($0) == 270 }, "left once = 270 for all")
rot.click(corner, modifiers: []); rot.rotate(by: 90)
check(rot.output == [photo, pdfURL] && rot.degrees(corner) == 0, "one file turned back is not saved")
rot.click(pdfURL, modifiers: .command); check(rot.selection == [corner, pdfURL], "⌘-click adds")
rot.click(photo, modifiers: []); rot.rotate(by: 90); rot.rotate(by: 180)
do { let r = try Converter.process(rot.output, .rotate, amounts: rot.amounts); check(r.count == 2 && info(r[0]).hasPrefix("2000x3000") && PDFDocument(url: r[1])!.page(at: 0)!.rotation == 270, "each file keeps its own angle") } catch { check(false, "rotate many \(error)") }
let res = EditPreviewModel(files: [photo, corner], format: .resize)
res.click(corner, modifiers: []); res.reduce = 50; res.click(photo, modifiers: [])
check(res.reduce == 0 && res.output == [corner] && res.amounts == [corner: 50], "resize only the selected file")
Settings.shared.mergePdfToImage = true
let mergedPngs = run(.png, pdfURL)
check(mergedPngs.count == 1 && mergedPngs[0].pathExtension == "png", "pdf -> png merges 3 pages into 1 png")
Settings.shared.mergePdfToImage = false
let splitPngs = run(.png, pdfURL)
check(splitPngs.count == 3, "pdf -> png with mergePdfToImage=false outputs 3 pngs")
Settings.shared.mergePdfToImage = true
print(failures == 0 ? "ALL PASS" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1)
