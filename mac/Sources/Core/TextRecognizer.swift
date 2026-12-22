import CoreGraphics
import Foundation
import os
import Vision

/// 屏幕取字：Vision 本地识别（文字 + 条码/二维码）。全程离线、不联网，
/// 不需要屏幕录制以外的任何权限。
///
/// 只用 macOS 11 起就稳定的 `VNImageRequestHandler` + `VNRecognizeTextRequest`，
/// 不碰 macOS 15 才有的新 Vision Swift 接口。
///
/// 非 `@MainActor`：识别耗时（大图可能上百毫秒到秒级），一律在后台队列上调用。
enum TextRecognizer {

    struct Result: Codable {
        /// 已按版面还原过换行/分段的文本。
        let text: String
        /// 画面里的二维码 / 条码内容（去重保序）。
        let barcodes: [String]

        var isEmpty: Bool { text.isEmpty && barcodes.isEmpty }
    }

    /// 识别语言组合。存 UserDefaults 用 rawValue，避免以后加语言时破坏旧配置。
    enum LanguageOption: String, CaseIterable, Identifiable {
        case chineseEnglish
        case english
        case chineseEnglishJapanese

        var id: String { rawValue }

        /// 用户选的取字语言（截图设置里的「识别语言」），存在截图的键下；默认中英混合。
        /// 放在 Core：快速入口对挂进来的图片取字时也照这个设置（docs/launcher/TECH_DESIGN.md §5.5）。
        static let defaultsKey = "screenshot.ocrLanguage"
        static var preferred: LanguageOption {
            LanguageOption(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .chineseEnglish
        }

        /// Vision 语言码，顺序即优先级。
        var visionLanguages: [String] {
            switch self {
            case .chineseEnglish: return ["zh-Hans", "en-US"]
            case .english: return ["en-US"]
            case .chineseEnglishJapanese: return ["zh-Hans", "en-US", "ja-JP"]
            }
        }

        var displayName: String {
            switch self {
            case .chineseEnglish: return L("screenshot.ocr.language.zhEn")
            case .english: return L("screenshot.ocr.language.en")
            case .chineseEnglishJapanese: return L("screenshot.ocr.language.zhEnJa")
            }
        }
    }

    /// 同步识别一张图。失败/无结果都返回空 `Result`，不抛错、不 crash。
    static func recognize(_ image: CGImage, languages: [String]) -> Result {
        guard isReadable(image) else { return Result(text: "", barcodes: []) }
        if !isBroken, let result = recognizeHere(image, languages: languages) { return result }
        noteBroken()
        return TextRecognizerHelper.run(.init(languages: languages), image: image)?.result ?? Result(text: "", barcodes: [])
    }

    /// 边长 ≤ 2 像素的图 Vision 直接报错，那不是识别坏了。
    private static func isReadable(_ image: CGImage) -> Bool { image.width > 2 && image.height > 2 }

    /// 本进程里的识别报过错：之后都换新进程认（见 `TextRecognizerHelper`）。
    private static let broken = OSAllocatedUnfairLock(initialState: false)
    private static var isBroken: Bool { broken.withLock { $0 } }
    static func noteBroken() {
        let isNew = broken.withLock { value -> Bool in
            defer { value = true }
            return !value
        }
        if isNew { Logger(subsystem: "com.baobox.app", category: "ocr").error("text recognition failed in this process, using a helper process from now on") }
    }

    /// 就在本进程里认；报错返回 nil。
    static func recognizeHere(_ image: CGImage, languages: [String]) -> Result? {
        let textRequest = VNRecognizeTextRequest()
        textRequest.recognitionLevel = .accurate
        textRequest.usesLanguageCorrection = true
        if !languages.isEmpty {
            textRequest.recognitionLanguages = languages
        }
        let barcodeRequest = VNDetectBarcodesRequest()

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        // 两个请求一起跑：同一张图只解码一次。任一请求抛错就整体降级为空结果。
        do {
            try handler.perform([textRequest, barcodeRequest])
        } catch {
            return nil
        }

        let observations = (textRequest.results ?? [])
        let text = layout(observations)

        var seen = Set<String>()
        var codes: [String] = []
        for observation in (barcodeRequest.results ?? []) {
            guard let payload = observation.payloadStringValue, !payload.isEmpty else { continue }
            if seen.insert(payload).inserted { codes.append(payload) }
        }
        return Result(text: text, barcodes: codes)
    }

    /// 一段字和它在图里的位置（归一化，原点左上）。
    struct Piece: Codable {
        let text: String
        let box: CGRect
    }

    /// 只认字、不拼版面，从上到下、从左到右（AI 操作电脑把画面上的字连同位置交给 AI）。
    /// 不做语言纠错：游戏、图表里多是单个数字。
    private static func piecesHere(_ image: CGImage, languages: [String]) -> [Piece]? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        if !languages.isEmpty { request.recognitionLanguages = languages }
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil else { return nil }
        return (request.results ?? []).compactMap { observation -> Piece? in
            guard let text = observation.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
            let box = observation.boundingBox
            return Piece(text: text, box: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
        }
        .sorted(by: readingOrder)
    }

    /// 切成几块分别认，再和整张的合起来：整张认时，零散的单个数字会漏、会认错（2048 棋盘上 8 成了 3，2026-12-21 实测）；
    /// 跨块的长句在块里是断的，用整张认出来的。
    /// nil = 识别失败（和「画面里没有字」是两回事）。
    static func pieces(_ image: CGImage, languages: [String], columns: Int, rows: Int) -> [Piece]? {
        guard isReadable(image) else { return [] }
        if !isBroken, let found = piecesHere(image, languages: languages, columns: columns, rows: rows) { return found }
        noteBroken()
        return TextRecognizerHelper.run(.init(languages: languages, columns: columns, rows: rows), image: image)?.pieces
    }

    static func piecesHere(_ image: CGImage, languages: [String], columns: Int, rows: Int) -> [Piece]? {
        guard let whole = piecesHere(image, languages: languages) else { return nil }
        guard columns * rows > 1 else { return whole }
        var kept: [Piece] = []
        func add(_ piece: Piece) {
            let isKnown = kept.contains { other in
                let shared = other.box.intersection(piece.box)
                return !shared.isNull && shared.width * shared.height > 0.3 * min(other.box.width * other.box.height, piece.box.width * piece.box.height)
            }
            if !isKnown { kept.append(piece) }
        }
        let size = CGSize(width: image.width, height: image.height)
        for tile in tiles(columns: columns, rows: rows) {
            let part = CGRect(x: tile.minX * size.width, y: tile.minY * size.height, width: tile.width * size.width, height: tile.height * size.height).integral
            guard let crop = image.cropping(to: part) else { continue }
            guard let found = piecesHere(crop, languages: languages) else { return nil }
            for piece in found where !isCut(piece.box, tile: tile) {
                add(Piece(text: piece.text, box: CGRect(x: tile.minX + piece.box.minX * tile.width, y: tile.minY + piece.box.minY * tile.height,
                                                        width: piece.box.width * tile.width, height: piece.box.height * tile.height)))
            }
        }
        whole.forEach(add)
        return kept.sorted(by: readingOrder)
    }

    /// 归一化的分块，相邻的互相多带一截，落在缝上的字至少在一块里是完整的。
    private static func tiles(columns: Int, rows: Int) -> [CGRect] {
        let width = 1 / CGFloat(columns), height = 1 / CGFloat(rows)
        return (0..<rows).flatMap { row in
            (0..<columns).map { column in
                CGRect(x: CGFloat(column) * width, y: CGFloat(row) * height, width: width, height: height)
                    .insetBy(dx: -width * 0.1, dy: -height * 0.1)
                    .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            }
        }
    }

    /// 贴着块的边（不是整张图的边）：多半是被切断的。
    private static func isCut(_ box: CGRect, tile: CGRect) -> Bool {
        let edge = 0.01
        return (box.minX < edge && tile.minX > 0) || (box.maxX > 1 - edge && tile.maxX < 0.999)
            || (box.minY < edge && tile.minY > 0) || (box.maxY > 1 - edge && tile.maxY < 0.999)
    }

    private static func readingOrder(_ a: Piece, _ b: Piece) -> Bool {
        abs(a.box.midY - b.box.midY) > min(a.box.height, b.box.height) / 2 ? a.box.midY < b.box.midY : a.box.minX < b.box.minX
    }

    // MARK: - 版面还原

    /// Vision 给的是一堆带 `boundingBox`（归一化、原点左下）的碎片，直接首尾相连会糊成一行。
    /// 这里按纵向中心聚成行、行内按横坐标排序，再按行距判断要不要空一行分段。
    private static func layout(_ observations: [VNRecognizedTextObservation]) -> String {
        var pieces: [(box: CGRect, text: String)] = []
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            pieces.append((observation.boundingBox, text))
        }
        guard !pieces.isEmpty else { return "" }

        // 自上而下（归一化坐标原点在左下，midY 大的在上）。
        pieces.sort { $0.box.midY > $1.box.midY }

        var lines: [[(box: CGRect, text: String)]] = []
        for piece in pieces {
            guard var last = lines.last else {
                lines.append([piece])
                continue
            }
            // 与当前行的平均中心相差不到半个行高，视为同一行（多栏排版会命中这里）。
            let averageMidY = last.reduce(0) { $0 + $1.box.midY } / CGFloat(last.count)
            let averageHeight = last.reduce(0) { $0 + $1.box.height } / CGFloat(last.count)
            if abs(piece.box.midY - averageMidY) < averageHeight * 0.5 {
                last.append(piece)
                lines[lines.count - 1] = last
            } else {
                lines.append([piece])
            }
        }

        var out = ""
        var previousMinY: CGFloat?
        var previousHeight: CGFloat = 0
        for line in lines {
            let ordered = line.sorted { $0.box.minX < $1.box.minX }
            var joined = ""
            for piece in ordered {
                joined = merge(joined, piece.text)
            }
            let minY = ordered.map { $0.box.minY }.min() ?? 0
            let maxY = ordered.map { $0.box.maxY }.max() ?? 0
            let height = max(maxY - minY, 0.0001)

            if let previousMinY {
                // 行距明显大于行高 → 认为是段落间隔，多空一行。
                let gap = previousMinY - maxY
                out += gap > max(previousHeight, height) * 0.8 ? "\n\n" : "\n"
            }
            out += joined
            previousMinY = minY
            previousHeight = height
        }
        return out
    }

    /// 行内拼接：中日韩之间不补空格，其余情况补一个 —— 否则中文会被塞满空格、英文会粘成一坨。
    private static func merge(_ left: String, _ right: String) -> String {
        guard !left.isEmpty else { return right }
        guard !right.isEmpty else { return left }
        if isCJK(left.unicodeScalars.last) || isCJK(right.unicodeScalars.first) {
            return left + right
        }
        return left + " " + right
    }

    private static func isCJK(_ scalar: Unicode.Scalar?) -> Bool {
        guard let value = scalar?.value else { return false }
        switch value {
        case 0x3000...0x303F,   // CJK 标点
             0x3040...0x30FF,   // 日文假名
             0x3400...0x4DBF,   // CJK 扩展 A
             0x4E00...0x9FFF,   // CJK 统一表意
             0xF900...0xFAFF,   // CJK 兼容表意
             0xFF00...0xFFEF:   // 全角字符
            return true
        default:
            return false
        }
    }
}
