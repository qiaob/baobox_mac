import AppKit
import UniformTypeIdentifiers

enum ResultMode {
    case standard   // 复制到剪贴板，按设置可同时落盘
    case saveOnly   // 仅落盘
}

/// 截图设置的 UserDefaults 访问（统一 screenshot. 前缀）。
enum ScreenshotSettings {
    static let autoSaveKey = "screenshot.autoSave"
    static let saveDirectoryKey = "screenshot.saveDirectory"
    static let filenameTemplateKey = "screenshot.filenameTemplate"
    static let historyLimitKey = "screenshot.historyLimit"

    static let defaultDirectory = "~/Pictures/Baobox"
    /// 按语言取默认模板：英文默认不含单词前缀 —— 模板会被 DateFormatter 直接解析，
    /// "Screenshot" 里的 S/c/r/e… 全是格式符，会产出乱码（中文字符无此问题）。
    static var defaultTemplate: String { L("screenshot.settings.defaultTemplate") }

    static var autoSave: Bool {
        UserDefaults.standard.object(forKey: autoSaveKey) as? Bool ?? true
    }

    static var saveDirectoryURL: URL {
        let path = UserDefaults.standard.string(forKey: saveDirectoryKey) ?? defaultDirectory
        let expanded = ((path.isEmpty ? defaultDirectory : path) as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    static var filenameTemplate: String {
        UserDefaults.standard.string(forKey: filenameTemplateKey) ?? defaultTemplate
    }

    /// 截图历史保留张数，默认 20。
    static var historyLimit: Int {
        let value = UserDefaults.standard.integer(forKey: historyLimitKey)
        return value == 0 ? 20 : value
    }

    /// 录屏是否采集系统声音（选区工具条与设置页共享，默认关）。
    static let recordSystemAudioKey = "screenshot.recordSystemAudio"
    static var recordSystemAudio: Bool {
        get { UserDefaults.standard.bool(forKey: recordSystemAudioKey) }
        set { UserDefaults.standard.set(newValue, forKey: recordSystemAudioKey) }
    }

    /// 录屏是否采集麦克风（第二条音轨；首次开启需系统麦克风授权）。
    static let recordMicrophoneKey = "screenshot.recordMicrophone"
    static var recordMicrophone: Bool {
        get { UserDefaults.standard.bool(forKey: recordMicrophoneKey) }
        set { UserDefaults.standard.set(newValue, forKey: recordMicrophoneKey) }
    }

    /// 录屏输出格式。GIF 无声音、≤10fps、宽度缩到 720px，适合短片段。
    enum RecordFormat: String {
        case mp4, gif
    }
    static let recordFormatKey = "screenshot.recordFormat"
    static var recordFormat: RecordFormat {
        RecordFormat(rawValue: UserDefaults.standard.string(forKey: recordFormatKey) ?? "") ?? .mp4
    }

    /// 屏幕标注画笔的作用范围。
    ///
    /// 默认**仅当前屏**：画布会吃掉整屏的鼠标事件，把所有屏一起盖住太霸道 ——
    /// 单屏模式下另一块屏完全不受影响，可以边画边在那边操作。
    enum DrawScreenScope: String, CaseIterable, Identifiable {
        case current
        case all

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .current: return L("screenshot.settings.drawScope.current")
            case .all: return L("screenshot.settings.drawScope.all")
            }
        }
    }

    static let drawScreenScopeKey = "screenshot.drawScreenScope"
    static var drawScreenScope: DrawScreenScope {
        let raw = UserDefaults.standard.string(forKey: drawScreenScopeKey) ?? ""
        return DrawScreenScope(rawValue: raw) ?? .current
    }

    /// 屏幕标注「保存画板」后是否弹预览窗。默认关 —— 演示/录屏中静默保存不打断；
    /// 开启则保存即结束标注并进入预览（复制/保存/贴图/取字）。
    static let drawSavePreviewKey = "screenshot.drawSavePreview"
    static var drawSavePreview: Bool {
        UserDefaults.standard.bool(forKey: drawSavePreviewKey)
    }

    /// 屏幕取字的识别语言组合，默认中英混合（读写都在 `TextRecognizer.LanguageOption`，快速入口也照它取字）。
    static let ocrLanguageKey = TextRecognizer.LanguageOption.defaultsKey
    static var ocrLanguageOption: TextRecognizer.LanguageOption {
        TextRecognizer.LanguageOption.preferred
    }

    /// 取字后直接复制、不弹结果窗，默认关（识别难免有错，默认给用户一次校对机会）。
    static let ocrAutoCopyOnlyKey = "screenshot.ocrAutoCopyOnly"
    static var ocrAutoCopyOnly: Bool {
        UserDefaults.standard.bool(forKey: ocrAutoCopyOnlyKey)
    }

    /// 系统声音 + 麦克风同录时，完成后把双音轨混为单轨（兼容只播首轨的播放器），默认开。
    static let recordMixAudioKey = "screenshot.recordMixAudio"
    static var recordMixAudio: Bool {
        UserDefaults.standard.object(forKey: recordMixAudioKey) as? Bool ?? true
    }

    /// 按模板生成消毒后的文件基名（不含扩展名）。截图与录屏共用。
    ///
    /// 模板含 "/" 会被 appendingPathComponent 当作子路径；模板写错时
    ///（如 "Screenshot yyyy" 中 S/c/r/e/n/h/o/t 全是 DateFormatter 的格式符）
    /// 还可能产出乱码甚至空串，让文件名退化成隐藏文件 ".png"。
    @MainActor
    static func filenameBase(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.dateFormat = filenameTemplate
        var base = formatter.string(from: date)
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty {
            formatter.dateFormat = defaultTemplate
            base = formatter.string(from: date)
        }
        return base
    }
}

/// 处理截图结果：复制到剪贴板 / 落盘。
enum ScreenshotResultHandler {
    @MainActor
    static func handle(image: CGImage, mode: ResultMode) {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }

        ScreenshotHistoryStore.shared.record(image: image)

        switch mode {
        case .standard:
            copyToPasteboard(png: png, cgImage: image)
            if ScreenshotSettings.autoSave {
                saveToDisk(png: png)
            }
        case .saveOnly:
            saveToDisk(png: png)
        }
    }

    /// 复制到剪贴板（PNG + TIFF 双格式，覆盖各类粘贴目标）。供历史找回复用。
    @MainActor
    static func copy(image: CGImage) {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        copyToPasteboard(png: png, cgImage: image)
    }

    /// 仅落盘、不记历史（预览窗这类已自行 record 过的场景；handle 会重复记）。
    @MainActor
    static func save(image: CGImage) {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        saveToDisk(png: png)
    }

    /// 记历史 + 按设置自动落盘 + 开预览窗（保存/取字/贴图/复制）。
    /// 长截屏完成与屏幕标注「保存画板」（开了弹窗设置时）共用这条链路。
    @MainActor
    static func presentPreview(image: CGImage, title: String) {
        ScreenshotHistoryStore.shared.record(image: image)
        if ScreenshotSettings.autoSave {
            save(image: image)
        }
        ImagePreviewWindow.present(image: image, title: title, actions: previewActions(for: image))
    }

    /// 只开预览窗（同一组按钮：保存 / 取字 / 贴图 / 复制），不记截图历史、不按设置自动落盘 ——
    /// 快速入口交来的图（贴进来的、剪贴板历史里的、访达里的图片文件）不是刚截的，记进截图历史、
    /// 自动往截图文件夹里存一份都不对（docs/launcher/TECH_DESIGN.md §5.5）。
    @MainActor
    static func presentPreviewOnly(image: CGImage, title: String) {
        ImagePreviewWindow.present(image: image, title: title, actions: previewActions(for: image))
    }

    @MainActor
    private static func previewActions(for image: CGImage) -> [ImagePreviewWindow.Action] {
        [
            ImagePreviewWindow.Action(title: L("screenshot.longshot.preview.save")) {
                save(image: image)
            },
            ImagePreviewWindow.Action(title: L("screenshot.longshot.preview.ocr")) {
                OCRResultWindow.present(image: image)
            },
            ImagePreviewWindow.Action(title: L("screenshot.longshot.preview.pin"), closesWindow: true) {
                ScreenshotTool.pinCentered(image)
            },
            ImagePreviewWindow.Action(title: L("screenshot.longshot.preview.copy"),
                                      isDefault: true, closesWindow: true) {
                copy(image: image)
            }
        ]
    }

    /// 快速入口「保存成文件」（docs/launcher/TECH_DESIGN.md §5.5）：照截图的保存位置和文件名模板存一份 PNG，
    /// 回执一句存到了哪（同一秒内重名时追加序号，同 `saveToDisk`）。交来的就是 PNG 字节时原样写、不重新编码；
    /// 别的格式（TIFF、JPEG、HEIC、图片文件）解码后编码成 PNG。解码、编码、写盘都在后台；失败时弹的说明同截图存盘失败。
    @MainActor
    static func saveFromLauncher(_ image: LauncherImage) {
        let dir = ScreenshotSettings.saveDirectoryURL
        let base = ScreenshotSettings.filenameBase(for: Date())
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome: Result<URL, Error>
            if let png = pngData(for: image) {
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let url = uniqueURL(in: dir, base: base, ext: "png")
                    try png.write(to: url)
                    outcome = .success(url)
                } catch {
                    outcome = .failure(error)
                }
            } else {
                outcome = .failure(CocoaError(.fileReadCorruptFile))
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch outcome {
                    case .success(let url):
                        let shown = (url.path as NSString).abbreviatingWithTildeInPath
                        NotifyCenter.shared.post(Notice(source: "screenshot", level: .ambient,
                                                        title: L("screenshot.launcher.saved \(shown)"),
                                                        icon: "square.and.arrow.down", isUserFeedback: true))
                    case .failure(let error):
                        reportSaveFailure(dir: dir, error: error)
                    }
                }
            }
        }
    }

    /// 要写进文件的 PNG：本来就是 PNG 字节就原样用；否则解码（不缩）再编码。读不出来为 nil。后台调。
    private static func pngData(for image: LauncherImage) -> Data? {
        if case .data(let data) = image, data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return data
        }
        guard let cgImage = LauncherImageLoader.cgImage(image, maxPixelCount: Int.max) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    private static func copyToPasteboard(png: Data, cgImage: CGImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        // TIFF 直接从 bitmap rep 编码，不经 NSImage：NSImage 的 tiffRepresentation 要先按
        // 「点尺寸 + 当前设备分辨率」选/渲一份 representation，混合 DPI（Retina + 1x 屏）
        // 时可能渲成低分辨率那份，粘出去的图发糊；rep 编码则与设备无关、逐像素保真。
        let rep = NSBitmapImageRep(cgImage: cgImage)
        if let tiff = rep.representation(using: .tiff, properties: [:]) {
            pasteboard.setData(tiff, forType: .tiff)
        }
    }

    @MainActor
    private static func saveToDisk(png: Data) {
        let dir = ScreenshotSettings.saveDirectoryURL
        let base = ScreenshotSettings.filenameBase(for: Date())

        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try png.write(to: uniqueURL(in: dir, base: base, ext: "png"))
        } catch {
            // 原先整条链路都是 try?：目录不可写、保存目录落在 TCC 保护目录（如 ~/Documents）
            // 被拒、磁盘写满，全部静默失败 —— 用户以为存下来了，其实什么都没有。
            reportSaveFailure(dir: dir, error: error)
        }
    }

    /// 另存为（截图历史、贴图）：写用户在面板里选的位置，失败时弹的说明同截图存盘失败。
    @MainActor
    static func write(png: Data, toChosen url: URL) {
        do {
            try png.write(to: url)
        } catch {
            reportSaveFailure(dir: url.deletingLastPathComponent(), error: error)
        }
    }

    @MainActor
    private static func reportSaveFailure(dir: URL, error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("screenshot.error.saveFailed")
        alert.informativeText = "\(dir.path)\n\(error.localizedDescription)"
        alert.alertStyle = .warning
        alert.runModal()
    }

    /// 文件名模板精确到秒，同一秒内连拍两张时后者会覆盖前者，这里追加序号避让。
    static func uniqueURL(in dir: URL, base: String, ext: String) -> URL {
        let first = dir.appendingPathComponent(base + "." + ext)
        guard FileManager.default.fileExists(atPath: first.path) else { return first }
        for n in 2...999 {
            let candidate = dir.appendingPathComponent("\(base)-\(n).\(ext)")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return dir.appendingPathComponent("\(base)-\(UUID().uuidString).\(ext)")
    }
}
