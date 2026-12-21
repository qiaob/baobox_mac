import AppKit
import os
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
        // 附属窗口照样画进来（默认就是）：全屏 Brave 的标签栏、地址栏就是附属窗口，去掉的话顶上一片空白。
        let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        if let image, !isBlank(image) { return Shot(image: image, frame: part) }
        // 截出来一片空白：改成只截这一扇窗（不带附属窗口，免得被缩小）。整扇都在屏幕里、没有拆出去的工具栏时位置才对得上。
        log.notice("picture \(image == nil ? "failed" : "blank", privacy: .public), \(windows.count) windows, \(config.width)x\(config.height)")
        guard #available(macOS 14.2, *), windows.count == 1, let window = windows.first, part.insetBy(dx: -1, dy: -1).contains(window.frame) else {
            return image.map { Shot(image: $0, frame: part) }
        }
        let single = SCStreamConfiguration()
        single.width = Int((window.frame.width * scale).rounded())
        single.height = Int((window.frame.height * scale).rounded())
        single.showsCursor = false
        single.captureResolution = .best
        single.ignoreShadowsSingleWindow = true
        single.includeChildWindows = false
        let retry = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: single)
        return (retry ?? image).map { Shot(image: $0, frame: retry == nil ? part : window.frame) }
    }

    private static let log = Logger(subsystem: "com.baobox.app", category: "aiguide")

    /// 整张一个颜色（或全透明）。
    private static func isBlank(_ image: CGImage) -> Bool {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return false }
        return (0..<4).allSatisfy { channel in
            let values = stride(from: channel, to: pixels.count, by: 4).map { pixels[$0] }
            return (values.max() ?? 0) - (values.min() ?? 0) <= 2
        }
    }

    private static func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
}
