import CoreGraphics

/// 把一块画面按格子认出来。后台线程调。
/// 框得不准是常事（AI 估的），所以每格先去掉混进来的格子缝，再看有没有东西、单独补认。
enum GuideGridReader {
    /// nil = 识别失败。
    static func read(_ image: CGImage, grid: GuideRegion.Grid, languages: [String]) -> [String]? {
        // 整块按原来的清晰度认一次最准（放大、转黑白反而会错，2026-12-21 实测）。
        guard let pieces = TextRecognizer.pieces(image, languages: languages, columns: 1, rows: 1) else { return nil }
        let found = grid.place(pieces.map { ($0.text, $0.box) })
        let pixels = pixels(image)
        return found.enumerated().map { index, text in
            if let text { return clean(text) }
            let cell = grid.cell(index), width = CGFloat(image.width), height = CGFloat(image.height)
            let area = CGRect(x: cell.minX * width, y: cell.minY * height, width: cell.width * width, height: cell.height * height)
            // 按短边算：表格的格子又宽又扁，字贴着左边，按宽度的比例收会把「-」「1」切掉。
            let inset = min(area.width, area.height) * 0.06
            let inner = GuideInk.trimmed(pixels, width: image.width, area: area.insetBy(dx: inset, dy: inset).integral)
            guard let ink = GuideInk.bounds(pixels, width: image.width, area: inner) else { return GuideRegion.Grid.empty }
            return alone(image, inner: inner, ink: ink, languages: languages).map(clean) ?? GuideRegion.Grid.unreadable
        }
    }

    /// 单个数字最容易漏：先照原样认，不行就把它并排放三份再认，三份一致才算。
    private static func alone(_ image: CGImage, inner: CGRect, ink: CGRect, languages: [String]) -> String? {
        guard let cell = image.cropping(to: inner) else { return nil }
        if let text = joined(cell, languages) { return text }
        let margin = ink.height * 0.35
        guard let tight = image.cropping(to: ink.insetBy(dx: -margin, dy: -margin).intersection(inner)), let row = repeated(tight, 3) else { return nil }
        guard let text = joined(row, languages)?.replacingOccurrences(of: " ", with: ""), text.count % 3 == 0 else { return nil }
        let one = String(text.prefix(text.count / 3))
        return one.isEmpty || one + one + one != text ? nil : one
    }

    private static func joined(_ image: CGImage, _ languages: [String]) -> String? {
        let text = (TextRecognizer.pieces(image, languages: languages, columns: 1, rows: 1) ?? []).map(\.text).joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    private static func repeated(_ image: CGImage, _ count: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width * count, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        for index in 0..<count { context.draw(image, in: CGRect(x: index * image.width, y: 0, width: image.width, height: image.height)) }
        return context.makeImage()
    }

    private static func clean(_ text: String) -> String { GuideText.oneLine(text, limit: 40).replacingOccurrences(of: "|", with: "/") }

    /// RGBA，从上到下。
    private static func pixels(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }
}
