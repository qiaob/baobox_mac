import AppKit
import ScreenCaptureKit

/// 给 AI 看的窗口画面（docs/ai-guide/DESIGN.md §2）。
/// 按屏幕区域截、只放进指定的几扇窗：图里的位置和屏幕坐标一一对应，别的 App 盖在上面也不会进来。
/// 不用「截单个窗口」：窗口挂着文件选择框之类的附属窗口时，系统把它们一起画进来再缩小，位置就全错了（2026-12-21 实测）。
enum GuideCapture {
    /// `frame` 是图对应的 CG 全局矩形；窗口有一截在屏幕外面时比窗口小。
    struct Shot {
        let image: CGImage
        let frame: CGRect
    }

    static func capture(windows ids: [Int], frame: CGRect) async -> Shot? {
        guard Permissions.hasScreenRecording,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.max(by: { area($0.frame.intersection(frame)) < area($1.frame.intersection(frame)) }) else { return nil }
        let windows = content.windows.filter { ids.contains(Int($0.windowID)) }
        let part = display.frame.intersection(frame).integral
        guard !windows.isEmpty, area(part) > 1 else { return nil }
        let filter = SCContentFilter(display: display, including: windows)
        let scale = max(CGFloat(filter.pointPixelScale), 1)
        let config = SCStreamConfiguration()
        config.sourceRect = part.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = Int((part.width * scale).rounded())
        config.height = Int((part.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        if #available(macOS 14.2, *) { config.includeChildWindows = false }
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
        return Shot(image: image, frame: part)
    }

    private static func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
}
