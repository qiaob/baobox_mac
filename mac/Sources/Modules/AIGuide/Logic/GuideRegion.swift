import CoreGraphics
import Foundation

/// 只读窗口里的一块画面（docs/ai-guide/ACTIONS.md「只看一块」）。纯逻辑，进 BaoboxTests。
struct GuideRegion: Equatable {
    /// 相对窗口左上角，单位点，和 click 的 x、y 同一套。
    let rect: CGRect
    /// 按格子返回；nil = 一段段带位置的字。
    let grid: Grid?

    struct Grid: Equatable {
        let columns: Int
        let rows: Int
    }

    /// 没给 `read_region` 返回 nil。
    static func parse(_ raw: [String: Any]) throws -> GuideRegion? {
        let hasGrid = raw["read_grid"].map { !($0 is NSNull) } ?? false
        guard let given = raw["read_region"], !(given is NSNull) else {
            if hasGrid { throw GuideArgumentError(message: "read_grid needs read_region") }
            return nil
        }
        guard let side = numbers(given), side.count == 4, side[2] >= 8, side[3] >= 8 else {
            throw GuideArgumentError(message: "read_region must be [x, y, width, height] in points from the window's top-left corner, at least 8 wide and high")
        }
        var grid: Grid?
        if hasGrid {
            guard let size = raw["read_grid"].flatMap(numbers), size.count == 2, size.allSatisfy({ (1...20).contains($0) && $0.rounded() == $0 }) else {
                throw GuideArgumentError(message: "read_grid must be [columns, rows], each 1 to 20")
            }
            grid = Grid(columns: Int(size[0]), rows: Int(size[1]))
        }
        return GuideRegion(rect: CGRect(x: side[0], y: side[1], width: side[2], height: side[3]), grid: grid)
    }

    /// 有的客户端把数组写成字符串，也认。
    private static func numbers(_ value: Any) -> [Double]? {
        let array = value as? [Any] ?? (value as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [Any] }
        guard let array else { return nil }
        let found = array.compactMap(GuideArguments.number)
        return found.count == array.count ? found : nil
    }
}

extension GuideRegion.Grid {
    /// 第几格（从左到右、从上到下）占图的哪一块，归一化。
    func cell(_ index: Int) -> CGRect {
        CGRect(x: CGFloat(index % columns) / CGFloat(columns), y: CGFloat(index / columns) / CGFloat(rows), width: 1 / CGFloat(columns), height: 1 / CGFloat(rows))
    }

    /// 把认出来的字放进格子。明显跨到隔壁格的不要（两格的数字被连成了一段），留给单独再认。
    func place(_ pieces: [(text: String, box: CGRect)]) -> [String?] {
        var cells = [String?](repeating: nil, count: columns * rows)
        var spoiled = Set<Int>()
        for piece in pieces {
            let x = piece.box.midX * CGFloat(columns), y = piece.box.midY * CGFloat(rows)
            guard x >= 0, y >= 0, Int(x) < columns, Int(y) < rows else { continue }
            let index = Int(y) * columns + Int(x)
            let left = piece.box.minX * CGFloat(columns), right = piece.box.maxX * CGFloat(columns)
            if left < floor(x) - 0.2 || right > floor(x) + 1.2 {
                for column in max(0, Int(left))...min(columns - 1, max(0, Int(right))) { spoiled.insert(Int(y) * columns + column) }
            } else {
                cells[index] = cells[index].map { $0 + " " + piece.text } ?? piece.text
            }
        }
        for index in spoiled { cells[index] = nil }
        return cells
    }

    static let empty = "."
    static let unreadable = "?"

    func text(_ cells: [String]) -> String {
        (0..<rows).map { row in cells[(row * columns)..<((row + 1) * columns)].joined(separator: " | ") }.joined(separator: "\n")
    }
}

/// 一小块像素里有没有东西：离这块最常见的颜色够远的点占到一定比例。
enum GuideInk {
    /// `pixels` 是 RGBA，每行 `width` 个点；`area` 是要看的那块（像素）。
    static func hasInk(_ pixels: [UInt8], width: Int, area: CGRect) -> Bool {
        let columns = Int(area.minX)..<max(Int(area.minX), Int(area.maxX)), rows = Int(area.minY)..<max(Int(area.minY), Int(area.maxY))
        guard !columns.isEmpty, !rows.isEmpty, (rows.upperBound - 1) * width + columns.upperBound <= pixels.count / 4 else { return false }
        var counts: [Int: Int] = [:]
        for y in rows {
            for x in columns {
                let at = (y * width + x) * 4
                counts[(Int(pixels[at]) >> 3) << 10 | (Int(pixels[at + 1]) >> 3) << 5 | Int(pixels[at + 2]) >> 3, default: 0] += 1
            }
        }
        guard let common = counts.max(by: { $0.value < $1.value })?.key else { return false }
        let base = [(common >> 10) * 8 + 4, ((common >> 5) & 31) * 8 + 4, (common & 31) * 8 + 4]
        var far = 0
        for y in rows {
            for x in columns {
                let at = (y * width + x) * 4
                if (0..<3).contains(where: { abs(Int(pixels[at + $0]) - base[$0]) > 24 }) { far += 1 }
            }
        }
        return far * 200 > columns.count * rows.count
    }
}
