import AppKit
import Carbon.HIToolbox

enum Language: String, CaseIterable, Identifiable {
    case en, vi
    var id: String { rawValue }
    var label: String { self == .en ? "English" : "Tiếng Việt" }
}

/// Câu chữ theo ngôn ngữ đang chọn: L("English", "Tiếng Việt"). Mặc định tiếng Anh.
func L(_ en: String, _ vi: String) -> String {
    Settings.shared.language == .vi ? vi : en
}

enum ModifierChoice: String, CaseIterable, Identifiable {
    case none, shift, option, control, command

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return L("None", "Không cần")
        case .shift: return "⇧ Shift"
        case .option: return "⌥ Option"
        case .control: return "⌃ Control"
        case .command: return "⌘ Command"
        }
    }

    var flag: NSEvent.ModifierFlags? {
        switch self {
        case .none: return nil
        case .shift: return .shift
        case .option: return .option
        case .control: return .control
        case .command: return .command
        }
    }
}

/// Độ nhạy lắc: 1 = nhạy nhất (lắc nhẹ là mở menu), 10 = phải lắc mạnh. Cùng công thức với bản Windows.
enum ShakeLevel {
    static let range = 1...10
    static let `default` = 5
    /// Mỗi nhịp lắc phải đi xa tối thiểu (point): 20 … 56
    static func minSwing(_ level: Int) -> CGFloat { CGFloat(20 + (level - 1) * 4) }
    /// Số lần đổi chiều cần có
    static func reversals(_ level: Int) -> Int { level <= 3 ? 3 : level <= 7 ? 4 : 5 }
}

/// Mức nén ảnh của nút "Nén ảnh"
enum CompressLevel: String, CaseIterable, Identifiable {
    case light, balanced, strong
    var id: String { rawValue }
    var label: String {
        switch self {
        case .light: return L("Light (best quality)", "Nhẹ (giữ nét nhất)")
        case .balanced: return L("Balanced", "Cân bằng")
        case .strong: return L("Strong (smallest)", "Mạnh (nhẹ nhất)")
        }
    }
    var quality: Double {
        switch self {
        case .light: return 0.8
        case .balanced: return 0.65
        case .strong: return 0.45
        }
    }
}

struct HotKey: Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32
    var display: String

    static let `default` = HotKey(keyCode: UInt32(kVK_Space),
                                  carbonModifiers: UInt32(optionKey) | UInt32(shiftKey),
                                  display: "⌥⇧Space")
}

/// Toàn bộ cài đặt, tự lưu vào UserDefaults.
final class Settings: ObservableObject {
    static let shared = Settings()
    private let defaults = UserDefaults.standard

    @Published var language: Language {
        didSet { defaults.set(language.rawValue, forKey: "language") }
    }
    /// App giải nén: "" = hỏi khi máy có app khác, "builtin" = SATF, còn lại là bundle id
    @Published var extractor: String {
        didSet { defaults.set(extractor, forKey: "extractor") }
    }
    /// App nén ZIP: "builtin" = SATF, còn lại là bundle id
    @Published var compressor: String {
        didSet { defaults.set(compressor, forKey: "compressor") }
    }
    @Published var shakeEnabled: Bool {
        didSet { defaults.set(shakeEnabled, forKey: "shakeEnabled") }
    }
    @Published var shakeModifier: ModifierChoice {
        didSet { defaults.set(shakeModifier.rawValue, forKey: "shakeModifier") }
    }
    @Published var shakeLevel: Int {
        didSet { defaults.set(shakeLevel, forKey: "shakeLevel") }
    }
    @Published var hotKeyEnabled: Bool {
        didSet {
            defaults.set(hotKeyEnabled, forKey: "hotKeyEnabled")
            HotKeyManager.shared.reload()
        }
    }
    @Published var hotKey: HotKey {
        didSet {
            defaults.set(Int(hotKey.keyCode), forKey: "hotKeyCode")
            defaults.set(Int(hotKey.carbonModifiers), forKey: "hotKeyMods")
            defaults.set(hotKey.display, forKey: "hotKeyDisplay")
            HotKeyManager.shared.reload()
        }
    }
    // Sửa ảnh
    @Published var compressLevel: CompressLevel {
        didSet { defaults.set(compressLevel.rawValue, forKey: "compressLevel") }
    }
    /// Dung lượng tối đa của nút "Dưới … MB", tính bằng KB
    @Published var targetSizeKB: Int {
        didSet { defaults.set(targetSizeKB, forKey: "targetSizeKB") }
    }
    /// Cạnh dài tối đa của nút "Thu nhỏ", tính bằng pixel
    @Published var resizeEdge: Int {
        didSet { defaults.set(resizeEdge, forKey: "resizeEdge") }
    }
    /// Gộp PDF nhiều trang thành một ảnh dài khi chuyển sang PNG/JPG
    @Published var mergePdfToImage: Bool {
        didSet { defaults.set(mergePdfToImage, forKey: "mergePdfToImage") }
    }
    /// Tự kiểm tra bản mới trên GitHub (mỗi ngày một lần)
    @Published var autoUpdateCheck: Bool {
        didSet { defaults.set(autoUpdateCheck, forKey: "autoUpdateCheck") }
    }
    static let targetSizeChoices = [200, 500, 1000, 2000, 5000]
    static let resizeEdgeChoices = [1080, 1280, 1920, 2560, 3840]

    /// Thông báo khi phím tắt không đăng ký được (trùng app khác)
    @Published var hotKeyError: String?

    private init() {
        language = Language(rawValue: defaults.string(forKey: "language") ?? "") ?? .en
        extractor = defaults.string(forKey: "extractor") ?? ""
        compressor = defaults.string(forKey: "compressor") ?? "builtin"
        shakeEnabled = defaults.object(forKey: "shakeEnabled") as? Bool ?? true

        // Mặc định chỉ cần lắc, không phải giữ phím nào
        shakeModifier = defaults.string(forKey: "shakeModifier").flatMap(ModifierChoice.init) ?? .none

        if let level = defaults.object(forKey: "shakeLevel") as? Int {
            shakeLevel = min(max(level, ShakeLevel.range.lowerBound), ShakeLevel.range.upperBound)
        } else {
            // Bản cũ chỉ có 3 mức Nhạy / Vừa / Khó
            switch defaults.string(forKey: "sensitivity") {
            case "easy": shakeLevel = 2
            case "hard": shakeLevel = 8
            default: shakeLevel = ShakeLevel.default
            }
        }
        hotKeyEnabled = defaults.object(forKey: "hotKeyEnabled") as? Bool ?? true
        compressLevel = CompressLevel(rawValue: defaults.string(forKey: "compressLevel") ?? "") ?? .balanced
        targetSizeKB = defaults.object(forKey: "targetSizeKB") as? Int ?? 1000
        resizeEdge = defaults.object(forKey: "resizeEdge") as? Int ?? 1920
        mergePdfToImage = defaults.object(forKey: "mergePdfToImage") as? Bool ?? true
        autoUpdateCheck = defaults.object(forKey: "autoUpdateCheck") as? Bool ?? true

        if let display = defaults.string(forKey: "hotKeyDisplay") {
            hotKey = HotKey(keyCode: UInt32(defaults.integer(forKey: "hotKeyCode")),
                            carbonModifiers: UInt32(defaults.integer(forKey: "hotKeyMods")),
                            display: display)
        } else {
            hotKey = .default
        }
    }
}

/// 500 -> "500 KB", 1000 -> "1 MB"
func sizeLabel(_ kb: Int) -> String {
    kb >= 1000 ? "\(kb / 1000) MB" : "\(kb) KB"
}
