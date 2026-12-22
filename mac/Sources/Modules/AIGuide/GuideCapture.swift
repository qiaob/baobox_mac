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

    /// 备好的截图范围，可以反复截。
    struct Target {
        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
        let windows: [SCWindow]
        let scale: CGFloat
        /// 截的那块，CG 全局坐标。
        let frame: CGRect
    }

    static func image(_ target: Target) async -> CGImage? {
        try? await SCScreenshotManager.captureImage(contentFilter: target.filter, configuration: target.configuration)
    }

    /// 一小块空白可能真是空白，也可能是没截到：空白时截整扇窗再裁一次。
    static func sure(_ image: CGImage?, _ target: Target, windows: [Int], window: CGRect) async -> CGImage? {
        if let image, !isBlank(image) { return image }
        guard let whole = await capture(windows: windows, frame: window) else { return image }
        let scale = CGFloat(whole.image.width) / whole.frame.width
        let part = target.frame.offsetBy(dx: -whole.frame.minX, dy: -whole.frame.minY)
        return whole.image.cropping(to: CGRect(x: part.minX * scale, y: part.minY * scale, width: part.width * scale, height: part.height * scale).integral) ?? image
    }

    static func pixels(_ image: CGImage) -> [UInt8] { pixels(image, width: image.width, height: image.height) ?? [] }

    /// 缩小了的样子，用来看画面有没有变。
    static func fingerprint(_ image: CGImage) -> [UInt8] { pixels(image, width: 128, height: 128) ?? [] }

    static func looksSame(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 6 }
    }

    /// RGBA，从上到下。
    private static func pixels(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    static func target(windows ids: [Int], frame: CGRect) async -> Target? {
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
        return Target(filter: filter, configuration: config, windows: windows, scale: scale, frame: part)
    }

    static func capture(windows ids: [Int], frame: CGRect) async -> Shot? {
        guard let target = await target(windows: ids, frame: frame) else { return nil }
        let windows = target.windows, part = target.frame, scale = target.scale, config = target.configuration
        // 附属窗口照样画进来（默认就是）：全屏 Brave 的标签栏、地址栏就是附属窗口，去掉的话顶上一片空白。
        let image = await image(target)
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
        guard let pixels = pixels(image, width: 32, height: 32) else { return false }
        return (0..<4).allSatisfy { channel in
            let values = stride(from: channel, to: pixels.count, by: 4).map { pixels[$0] }
            return (values.max() ?? 0) - (values.min() ?? 0) <= 2
        }
    }

    private static func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
}
