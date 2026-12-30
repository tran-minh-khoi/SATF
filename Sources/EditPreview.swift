import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// Cửa sổ xem trước khi gộp PDF, ghép dọc (sắp xếp, thêm, bỏ file), xoay (chọn chiều) và thu nhỏ (chọn %). Cùng kiểu với khay.
final class EditPreviewController {
    static let shared = EditPreviewController()
    private(set) var panel: FloatingPanel?

    /// Chỉ có một cửa sổ: thả file mới thì thay cho lần đang chọn dở
    func show(_ files: [URL], format: Format) {
        close()
        let model = EditPreviewModel(files: files, format: format)
        let host = ClickThroughHost(rootView: EditPreviewView(model: model, onCancel: { [weak self] in
            self?.close()
        }, onSave: { [weak self] in
            // Giữ cửa sổ mở và hiện "Đang lưu…" tới khi xong; lỗi thì vẫn còn nguyên lựa chọn để thử lại
            model.saving = true
            let panel = self?.panel
            RadialMenuController.convert(model.output, to: format, amounts: model.amounts, showProgressAfter: .infinity, onFinish: { ok in
                model.saving = false
                if ok, let self, self.panel === panel { self.close() }
            })
        }))
        let panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize))
        panel.contentView = host
        panel.place(near: NSEvent.mouseLocation)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }

    private func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}

final class EditPreviewModel: ObservableObject {
    let format: Format
    @Published var files: [URL]
    /// Nút xoay và thanh trượt chỉ áp dụng cho file đang chọn. Mới mở: chọn hết.
    @Published var selection: Set<URL>
    /// Góc đang hiện của từng file, cộng dồn (có thể âm hoặc quá 360) để hình xoay đúng chiều vừa bấm
    @Published private(set) var angles: [URL: Int] = [:]
    /// Giảm bao nhiêu % chiều rộng và chiều cao, riêng từng file
    @Published private(set) var reductions: [URL: Int] = [:]
    /// Tổng dung lượng sau khi thu nhỏ; nil = đang tính
    @Published var newBytes: Int?
    @Published var saving = false
    private var measured: [URL: (percent: Int, bytes: Int)] = [:]
    /// File cuối cùng được bấm, làm mốc cho Shift-click
    private var anchor: URL?

    init(files: [URL], format: Format) {
        self.files = files
        self.format = format
        selection = Set(files)
    }

    /// Độ xoay theo chiều kim đồng hồ: 0, 90, 180, 270
    func degrees(_ file: URL) -> Int { (((angles[file] ?? 0) % 360) + 360) % 360 }
    /// Còn lại bao nhiêu % sau khi giảm
    func percent(_ file: URL) -> Int { 100 - (reductions[file] ?? 0) }

    func rotate(by angle: Int) { for f in selection { angles[f, default: 0] += angle } }

    /// Thanh trượt: hiện mức của file đang chọn đầu tiên, kéo thì đặt cho cả nhóm đang chọn
    var reduce: Double {
        get { Double(files.first(where: selection.contains).flatMap { reductions[$0] } ?? 0) }
        set {
            let n = Int(newValue.rounded())
            guard selection.contains(where: { reductions[$0] ?? 0 != n }) else { return }
            for f in selection { reductions[f] = n }
        }
    }

    /// File sẽ lưu: chỉ những file đã xoay / đã giảm (gộp, ghép thì lấy hết)
    var output: [URL] {
        switch format {
        case .rotate: return files.filter { degrees($0) != 0 }
        case .resize: return files.filter { percent($0) != 100 }
        default: return files.count > 1 ? files : []   // bỏ bớt còn một file thì không có gì để gộp
        }
    }
    var amounts: [URL: Int] {
        Dictionary(output.map { ($0, format == .rotate ? degrees($0) : percent($0)) }, uniquingKeysWith: { a, _ in a })
    }

    /// Bấm: chọn riêng file đó. ⌘: thêm/bỏ. Shift: chọn cả đoạn từ file bấm trước.
    func click(_ file: URL, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) {
            if selection.contains(file) { selection.remove(file) } else { selection.insert(file) }
        } else if modifiers.contains(.shift), let a = anchor, let i = files.firstIndex(of: a), let j = files.firstIndex(of: file) {
            selection.formUnion(files[min(i, j)...max(i, j)])
        } else {
            selection = [file]
        }
        anchor = file
    }

    /// Thêm file vào cuối danh sách gộp / ghép. Trả về false nếu loại file này không gộp được.
    @discardableResult
    func add(_ file: URL) -> Bool {
        guard Converter.canCombine(file, format) else { return false }
        if !files.contains(where: { $0.standardizedFileURL == file.standardizedFileURL }) { files.append(file) }
        return true
    }

    func move(_ i: Int, by offset: Int) {
        guard files.indices.contains(i), files.indices.contains(i + offset) else { return }
        files.swapAt(i, i + offset)
    }

    /// Nén thử để biết dung lượng thật. Người dùng còn đang kéo thì bỏ lần tính cũ.
    @MainActor func measure() async {
        newBytes = nil
        try? await Task.sleep(nanoseconds: 300_000_000)
        var total = 0
        for file in files {
            if Task.isCancelled { return }
            let percent = percent(file)
            if percent == 100 { total += Converter.fileSize(file); continue }
            if let m = measured[file], m.percent == percent { total += m.bytes; continue }
            // Không đọc được ảnh thì tính như giữ nguyên, lúc lưu sẽ báo lỗi rõ
            let size = await Task.detached(operation: { Converter.resizedBytes(file, percent: percent) }).value ?? Converter.fileSize(file)
            measured[file] = (percent, size)
            total += size
        }
        if !Task.isCancelled { newBytes = total }
    }
}

struct EditPreviewView: View {
    @ObservedObject var model: EditPreviewModel
    let onCancel: () -> Void
    let onSave: () -> Void
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 12) {
            card
            // Nút tách khỏi khung, như khay
            HStack(spacing: 14) {
                if model.format == .rotate {
                    Group {
                        RoundButton(symbol: "rotate.left", help: L("Turn left 90°", "Xoay trái 90°")) { _ in model.rotate(by: -90) }
                        RoundButton(text: "180°", help: L("Turn 180°", "Xoay 180°")) { _ in model.rotate(by: 180) }
                        RoundButton(symbol: "rotate.right", help: L("Turn right 90°", "Xoay phải 90°")) { _ in model.rotate(by: 90) }
                    }
                    .opacity(model.selection.isEmpty ? 0.4 : 1)
                    .disabled(model.selection.isEmpty || model.saving)
                }
                saveButton
            }
        }
        .padding(14)   // chừa chỗ cho bóng
    }

    private var saveButton: some View {
        Button(action: onSave) {
            HStack(spacing: 6) {
                if model.saving {
                    ProgressView().controlSize(.small).environment(\.colorScheme, .dark)
                    Text(L("Saving…", "Đang lưu…"))
                } else {
                    Text(model.format == .mergePDF ? L("Merge", "Gộp") : model.format == .longImage ? L("Stack", "Ghép") : L("Save a copy", "Lưu bản mới"))
                }
            }
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .frame(height: 40)
            .background(Capsule().fill(Color.accentColor).shadow(color: .black.opacity(0.15), radius: 4, y: 2))
            .contentShape(Capsule())
        }
        .buttonStyle(PressScale())
        .keyboardShortcut(.defaultAction)
        .opacity(model.output.isEmpty ? 0.4 : 1)
        .disabled(model.output.isEmpty || model.saving)
    }

    private var card: some View {
        VStack(spacing: 10) {
            header
            Group {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(targeted ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03))
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                        .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.5))
                    if model.format.combinesFiles { mergeList.padding(2) } else { grid }
                }
                .frame(height: 230)
                .onDrop(of: model.format.combinesFiles ? [UTType.fileURL] : [], isTargeted: $targeted) { providers in
                    ShelfModel.eachFile(in: providers) { file in
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) { if !model.add(file) { NSSound.beep() } }
                    }
                    return true
                }
                if model.format == .resize { resizeControls }
            }
            .opacity(model.saving ? 0.5 : 1)
            .disabled(model.saving)
            Text(hint)
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(width: 300)
        .background { GlassSurface(shape: RoundedRectangle(cornerRadius: 22, style: .continuous), base: 0.6) }
        .background {   // ⌘A chọn tất cả
            Button("") { model.selection = Set(model.files) }.keyboardShortcut("a").opacity(0).accessibilityHidden(true)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: model.format.symbol)
                .foregroundStyle(Color.accentColor)
            Text(model.format.label)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .fixedSize()
            Text("\(model.files.count)")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(Capsule().fill(Color.primary.opacity(0.1)))
            WindowDragArea()
                .frame(maxWidth: .infinity, minHeight: 22)
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help(L("Cancel (Esc)", "Huỷ (Esc)"))
            .accessibilityLabel(L("Cancel", "Huỷ"))
        }
        .frame(height: 22)
    }

    private var hint: String {
        switch model.format {
        case _ where model.saving: return L("Working…", "Đang xử lý…")
        case .mergePDF, .longImage: return L("Drag to reorder · drop more files to add", "Kéo để sắp xếp · thả thêm file vào đây")
        case _ where model.files.count > 1:
            return L("\(model.selection.count)/\(model.files.count) selected · drag or ⌘-click to pick", "Đã chọn \(model.selection.count)/\(model.files.count) · kéo hoặc ⌘-bấm để chọn")
        case .rotate where model.files.contains { Converter.kind(of: $0) == .pdf }: return L("Every PDF page is turned", "Mọi trang PDF đều được xoay")
        default: return L("The original stays unchanged", "File gốc giữ nguyên")
        }
    }

    // MARK: - Gộp PDF, ghép dọc

    private var mergeList: some View {
        List {
            ForEach(Array(model.files.enumerated()), id: \.element) { i, file in
                HStack(spacing: 8) {
                    Text("\(i + 1)")
                        .font(.system(size: 10, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 18)
                    FileThumbnail(url: file, side: 42)
                    Text(file.lastPathComponent).font(.system(size: 11)).lineLimit(2).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Button { animate { model.move(i, by: -1) } } label: { Image(systemName: "chevron.up") }
                        .disabled(i == 0)
                        .accessibilityLabel(L("Move up", "Đưa lên"))
                    Button { animate { model.move(i, by: 1) } } label: { Image(systemName: "chevron.down") }
                        .disabled(i == model.files.count - 1)
                        .accessibilityLabel(L("Move down", "Đưa xuống"))
                    Button { animate { model.files.removeAll { $0 == file } } } label: {
                        Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical)
                    }
                    .help(L("Remove from the list", "Bỏ khỏi danh sách"))
                    .accessibilityLabel(L("Remove", "Bỏ"))
                }
                .buttonStyle(.borderless)
                .listRowSeparator(.hidden)
            }
            .onMove { model.files.move(fromOffsets: $0, toOffset: $1) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .overlay {
            if model.files.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc").font(.system(size: 28, weight: .light))
                    Text(L("Drop files here", "Kéo file vào đây")).font(.system(size: 12, weight: .medium, design: .rounded))
                }
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary)
                .allowsHitTesting(false)
            }
        }
    }

    private func animate(_ change: () -> Void) { withAnimation(.spring(response: 0.32, dampingFraction: 0.8), change) }

    // MARK: - Xoay, thu nhỏ

    private var grid: some View {
        let single = model.files.count == 1
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: single ? 200 : 78), spacing: 6)], spacing: 8) {
                ForEach(model.files, id: \.self) { tile($0, single: single).marqueeTile($0) }
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 230, alignment: .top)
            .modifier(Marquee(selection: single ? .constant([]) : $model.selection, overTiles: !single))
        }
    }

    /// Ô file cùng kiểu với khay: đang chọn thì có nền và viền màu
    private func tile(_ file: URL, single: Bool) -> some View {
        let selected = !single && model.selection.contains(file)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(spacing: 3) {
            FileThumbnail(url: file, side: single ? 150 : 60)
                .rotationEffect(.degrees(Double(model.angles[file] ?? 0)))
                .animation(.spring(response: 0.32, dampingFraction: 0.75), value: model.angles[file])
            Text(file.lastPathComponent).font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
            Text(detail(file))
                .font(.system(size: 9.5)).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 6).padding(.horizontal, 3)
        .frame(maxWidth: .infinity)
        .background(shape.fill(selected ? Color.accentColor.opacity(0.22) : .clear))
        .overlay(shape.strokeBorder(Color.accentColor.opacity(selected ? 0.7 : 0), lineWidth: 1.5))
        .contentShape(shape)
        .onTapGesture { if !single { model.click(file, modifiers: NSEvent.modifierFlags) } }
        .animation(.easeOut(duration: 0.12), value: selected)
        .help(file.path)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { if !single { model.click(file, modifiers: .command) } }
    }

    /// Dòng nhỏ dưới tên: góc xoay, hoặc giảm bao nhiêu %
    private func detail(_ file: URL) -> String {
        if model.format == .rotate { return "\(model.degrees(file))°" }
        let reduce = 100 - model.percent(file)
        return reduce == 0 ? L("Unchanged", "Giữ nguyên") : "−\(reduce)%"
    }

    private var resizeControls: some View {
        let reduce = Int(model.reduce)
        return VStack(spacing: 4) {
            HStack {
                Text(L("Reduce by \(reduce)%", "Giảm \(reduce)%"))
                Spacer()
                Text(L("\(100 - reduce)% left", "Còn \(100 - reduce)%")).foregroundStyle(Color.accentColor)
            }
            .font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
            ColorSlider(value: $model.reduce, range: 0...95, label: L("Reduce by", "Giảm"))
                .opacity(model.selection.isEmpty ? 0.4 : 1)
                .disabled(model.selection.isEmpty)
            HStack(spacing: 5) {
                Text(L("File size", "Dung lượng"))
                Spacer()
                Text(bytes(model.files.reduce(0) { $0 + Converter.fileSize($1) }) + " →")
                if let new = model.newBytes { Text(bytes(new)) } else { ProgressView().controlSize(.mini) }
            }
            .font(.system(size: 11, design: .rounded)).monospacedDigit().foregroundStyle(.secondary)
            .frame(height: 16)
        }
        .task(id: model.reductions) { await model.measure() }
    }

    private func bytes(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
}

/// Thanh trượt có màu: cầm nút kéo, bấm vào chỗ bất kỳ trên thanh, hoặc phím ← →.
private struct ColorSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String
    @State private var dragging = false
    @State private var hovering = false

    var body: some View {
        GeometryReader { g in
            let knob: CGFloat = 18, span = max(g.size.width - knob, 1), length = range.upperBound - range.lowerBound
            let x = span * (value - range.lowerBound) / length
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1)).frame(height: 7)
                Capsule().fill(Color.accentColor).frame(width: x + knob / 2, height: 7)
                Circle().fill(.white)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .scaleEffect(dragging ? 1.15 : hovering ? 1.08 : 1)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { d in
                    dragging = true
                    value = min(max(range.lowerBound + (d.location.x - knob / 2) / span * length, range.lowerBound), range.upperBound)
                }
                .onEnded { _ in dragging = false })
        }
        .frame(height: 24)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: dragging)
        .focusable()
        .onMoveCommand { d in
            if d == .left { value = max(value - 1, range.lowerBound) } else if d == .right { value = min(value + 1, range.upperBound) }
        }
        .accessibilityRepresentation { Slider(value: $value, in: range) { Text(label) } }
    }
}

/// Hình thu nhỏ của file (trang đầu với PDF, Word…), lấy từ Quick Look. Đang tải thì hiện vòng xoay, không có thì hiện icon.
struct FileThumbnail: View {
    let url: URL
    let side: CGFloat
    @State private var image: NSImage?
    @State private var loading = true

    var body: some View {
        Image(nsImage: image ?? NSWorkspace.shared.icon(forFile: url.path))
            .resizable()
            .scaledToFit()
            .frame(width: side, height: side)
            .opacity(loading ? 0.3 : 1)
            .overlay { if loading { ProgressView().controlSize(.small) } }
            .accessibilityHidden(true)   // tên file đã có ngay bên cạnh
            .task(id: url) {
                let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: 2, representationTypes: .thumbnail)
                image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
                loading = false
            }
    }
}
