import CoreGraphics
import Foundation

/// 圈、气泡摆哪，截图缩多少。矩形都是同一套坐标（气泡用 AppKit：y 向上）。
enum GuideGeometry {
    /// 描边离目标多远。
    static let ringPadding: CGFloat = 5
    /// 描边窗比描边再大一圈，给外发光留地方。
    static let glowMargin: CGFloat = 10
    /// 气泡离描边多远。
    static let bubbleGap: CGFloat = 12
    static let screenMargin: CGFloat = 8
    /// 截图长边上限（像素）。各家模型都收得下，也省 token。
    static let maxImageEdge: CGFloat = 1568

    /// 目标露在外面的那部分；露得太少（两边都不到 8 点，本来就小的除外）算看不见。
    /// 文本框、网页区域的矩形可能比窗口还高，圈和「点没点中」都只按露出来的算。
    static func visiblePart(_ frame: CGRect, in clip: CGRect) -> CGRect? {
        let part = frame.intersection(clip)
        guard !part.isNull, part.width >= min(8, frame.width), part.height >= min(8, frame.height), part.width > 0, part.height > 0 else { return nil }
        return part
    }

    /// 屏幕外的目标对应的那小段屏幕边（给气泡定位）。
    static func edgeRect(of frame: CGRect, in screen: CGRect) -> CGRect {
        CGRect(x: max(screen.minX, min(frame.midX, screen.maxX - 1)), y: max(screen.minY, min(frame.midY, screen.maxY - 1)), width: 1, height: 1)
    }

    static func ringRect(target: CGRect) -> CGRect { target.insetBy(dx: -ringPadding, dy: -ringPadding) }

    /// 点在圈里（含描边的外扩）算点中。
    static func isHit(_ point: CGPoint, target: CGRect) -> Bool { ringRect(target: target).contains(point) }

    /// 气泡的左下角。依次试：下、上、右、左；都放不下时放下面再夹回屏幕里（会盖住目标，只在目标几乎占满屏幕时发生）。
    static func bubbleOrigin(size: CGSize, target: CGRect, visible: CGRect) -> CGPoint {
        let ring = ringRect(target: target)
        let area = visible.insetBy(dx: screenMargin, dy: screenMargin)
        func clampX(_ x: CGFloat) -> CGFloat { max(area.minX, min(x, area.maxX - size.width)) }
        func clampY(_ y: CGFloat) -> CGFloat { max(area.minY, min(y, area.maxY - size.height)) }
        let x = clampX(ring.midX - size.width / 2)
        let y = clampY(ring.midY - size.height / 2)
        let candidates = [
            CGPoint(x: x, y: ring.minY - bubbleGap - size.height),
            CGPoint(x: x, y: ring.maxY + bubbleGap),
            CGPoint(x: ring.maxX + bubbleGap, y: y),
            CGPoint(x: ring.minX - bubbleGap - size.width, y: y),
        ]
        let fit = candidates.first { area.contains(CGRect(origin: $0, size: size)) }
        let origin = fit ?? CGPoint(x: x, y: clampY(ring.minY - bubbleGap - size.height))
        return CGPoint(x: origin.x.rounded(), y: origin.y.rounded())
    }

    /// 截图的像素尺寸：一个像素对一个点，长边超过上限才缩。
    static func imageSize(window: CGSize) -> (size: CGSize, pointsPerPixel: CGFloat) {
        let longest = max(window.width, window.height)
        let factor = max(1, longest / maxImageEdge)
        return (CGSize(width: max(1, (window.width / factor).rounded()), height: max(1, (window.height / factor).rounded())), factor)
    }

    /// App 全屏时，系统把标签栏 / 工具栏拆成单独一扇窗贴在上面（Brave：1512×75）。它是不是 `main` 的那一条。
    static func isToolbar(_ strip: CGRect, of main: CGRect) -> Bool {
        abs(strip.minX - main.minX) <= 2 && abs(strip.width - main.width) <= 2 && abs(strip.maxY - main.minY) <= 4
            && strip.height <= 160 && strip.height < main.height / 2
    }
}
