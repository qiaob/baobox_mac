import AppKit
import os

/// 只看窗口里的一块：`look` 直接读；`press` / `click` 先记下样子，做完等它变了又停下再读。
extension AIGuideService {
    struct RegionWatch {
        let region: GuideRegion
        let windowID: Int
        let windowFrame: CGRect
        let windows: [Int]
        let target: GuideCapture.Target
        /// 动手之前的样子。
        let before: [UInt8]?
    }

    private static let regionLog = Logger(subsystem: "com.baobox.app", category: "aiguide")

    /// 确认能截（没有密码框、分得清是哪扇窗），备好要截的范围。
    func watchRegion(_ region: GuideRegion, pid: pid_t, window: Int?, remember: Bool) async -> Result<RegionWatch, GuideArgumentError> {
        func failed(_ text: String) -> Result<RegionWatch, GuideArgumentError> { .failure(GuideArgumentError(message: text)) }
        let start = Date()
        guard let found = await Self.touching(pid, { WindowReader.picture(pid: pid, windowID: window) }) else {
            return failed("The window is not on the current desktop. Call look without read_region.")
        }
        switch found.answer {
        case .passwordField: return failed("The region was not read: the window has a password field.")
        case .unsure: return failed("The region was not read: Baobox could not make sure that the window has no password field.")
        case .allowed: break
        }
        let frame = found.window.frame
        let area = region.rect.offsetBy(dx: frame.minX, dy: frame.minY)
        // 分了格子的不能悄悄裁掉一截：格子就对不上了。
        guard region.grid == nil ? area.intersects(frame) : frame.insetBy(dx: -1, dy: -1).contains(area) else {
            return failed("read_region is outside the window, which is \(Int(frame.width))x\(Int(frame.height)).")
        }
        guard let target = await GuideCapture.target(windows: found.pictureWindows, frame: area.intersection(frame)),
              region.grid == nil || target.frame.insetBy(dx: -1, dy: -1).contains(area) else {
            return failed("The region could not be captured: it is off the screen, or Baobox lacks the \(Permissions.screenRecordingName) permission.")
        }
        let before = remember ? await GuideCapture.image(target).map(GuideCapture.fingerprint) : nil
        Self.regionLog.notice("region ready in \(Date().timeIntervalSince(start), format: .fixed(precision: 2))s")
        return .success(RegionWatch(region: region, windowID: found.window.id, windowFrame: frame, windows: found.pictureWindows, target: target, before: before))
    }

    /// 窗口还在原处；换了、挪了、关了就不能照原来的范围读。
    nonisolated static func isInPlace(_ watch: RegionWatch) -> Bool {
        WindowReader.screenWindows().contains {
            // 全屏时工具栏是另一扇窗，记下的矩形是合起来的。
            $0.id == watch.windowID && (watch.windows.count == 1 ? watch.windowFrame == $0.frame : watch.windowFrame.contains($0.frame))
        }
    }

    /// 等画面变了又停下来，再认。`settle` 为 false = 直接认眼前的。
    func readRegion(_ watch: RegionWatch, settle: Bool) async -> String {
        let start = Date()
        var note = ""
        var image: CGImage?
        if settle {
            var last: [UInt8]?, same = 0, changed = false
            try? await Task.sleep(nanoseconds: 80_000_000)
            while true {
                image = await GuideCapture.image(watch.target)
                let now = image.map(GuideCapture.fingerprint)
                if let now, let before = watch.before, !GuideCapture.looksSame(now, before) { changed = true }
                same = now != nil && last.map { GuideCapture.looksSame($0, now!) } == true ? same + 1 : 0
                last = now
                let elapsed = Date().timeIntervalSince(start)
                // 没变化的多等一会儿：可能还没开始动。
                if same >= 2, elapsed > (changed ? 0.2 : 0.6) { break }
                if elapsed > 2.5 {
                    note = " It is still moving, so this may be a state in between."
                    break
                }
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            if watch.before != nil, !changed { note = " The region did not change." }
        } else {
            image = await GuideCapture.image(watch.target)
        }
        let settled = Date()
        guard let image = await GuideCapture.sure(image, watch.target, windows: watch.windows, window: watch.windowFrame) else {
            return "The region could not be captured. Look again."
        }
        let text = await Self.inBackground { Self.recognize(image, watch) }
        Self.regionLog.notice("region: settle \(settled.timeIntervalSince(start), format: .fixed(precision: 2))s, recognize \(Date().timeIntervalSince(settled), format: .fixed(precision: 2))s")
        return "Region of window \(watch.windowID)." + note + "\n" + (text ?? "Recognizing the text failed. This does not mean that there is no text. Try once more.")
    }

    private nonisolated static func recognize(_ image: CGImage, _ watch: RegionWatch) -> String? {
        let languages = TextRecognizer.LanguageOption.preferred.visionLanguages
        let size = watch.target.frame.size
        guard let grid = watch.region.grid else {
            let left = watch.target.frame.minX - watch.windowFrame.minX, top = watch.target.frame.minY - watch.windowFrame.minY
            guard let pieces = pictureLines(image, size: size, origin: CGPoint(x: left, y: top)) else { return nil }
            return pieces.isEmpty ? "No text recognized." : pieces.joined(separator: "\n")
        }
        // 格子图小，整块按原来的清晰度认一次最准（放大、转黑白反而会错，2026-12-21 实测）。
        guard let pieces = TextRecognizer.pieces(image, languages: languages, columns: 1, rows: 1) else { return nil }
        let found = grid.place(pieces.map { ($0.text, $0.box) })
        let pixels = GuideCapture.pixels(image)
        let cells = found.enumerated().map { index, text -> String in
            if let text { return GuideText.oneLine(text, limit: 40).replacingOccurrences(of: "|", with: "/") }
            let cell = grid.cell(index)
            // 往里收一点：格子之间的缝不算。
            let area = CGRect(x: cell.minX * CGFloat(image.width), y: cell.minY * CGFloat(image.height),
                              width: cell.width * CGFloat(image.width), height: cell.height * CGFloat(image.height))
            let inner = area.insetBy(dx: area.width * 0.14, dy: area.height * 0.14).integral
            guard GuideInk.hasInk(pixels, width: image.width, area: inner) else { return GuideRegion.Grid.empty }
            let alone = image.cropping(to: inner).flatMap { TextRecognizer.pieces($0, languages: languages, columns: 1, rows: 1) } ?? []
            let text = alone.map(\.text).joined(separator: " ")
            return text.isEmpty ? GuideRegion.Grid.unreadable : GuideText.oneLine(text, limit: 40).replacingOccurrences(of: "|", with: "/")
        }
        return "\(grid.columns) columns x \(grid.rows) rows; \".\" = empty, \"?\" = something is there but could not be read:\n" + grid.text(cells)
    }
}
