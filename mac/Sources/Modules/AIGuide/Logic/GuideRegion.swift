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

/// 一小块像素里有没有东西。`pixels` 是 RGBA，每行 `width` 个点；`area` 是要看的那块（像素）。
enum GuideInk {
    /// 有东西的范围；nil = 空的。离这块最常见的颜色够远的点占到一定比例才算。
    static func bounds(_ pixels: [UInt8], width: Int, area: CGRect) -> CGRect? {
        guard let map = Map(pixels, width: width, area: area) else { return nil }
        var left = Int.max, right = -1, top = Int.max, bottom = -1, count = 0
        for y in 0..<map.height {
            for x in 0..<map.width where map.far[y * map.width + x] {
                count += 1
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
            }
        }
        // 一小点东西：贴着边的是没切干净的缝，不贴边的是字（表格里的「-」）。
        let touches = left == 0 || top == 0 || right == map.width - 1 || bottom == map.height - 1
        guard count * 200 > map.width * map.height || (count >= 6 && !touches) else { return nil }
        return CGRect(x: Int(area.minX) + left, y: Int(area.minY) + top, width: right - left + 1, height: bottom - top + 1)
    }

    /// 去掉贴边混进来的格子缝、隔壁格：四边往里四分之一以内，几乎整行（列）都不是本格底色的，连同它外面的都不要。
    static func trimmed(_ pixels: [UInt8], width: Int, area: CGRect) -> CGRect {
        guard let map = Map(pixels, width: width, area: area) else { return area }
        // 只看中间那段：边上有圆角、有另一个方向的缝。
        func isLine(row y: Int) -> Bool {
            let range = (map.width / 4)..<(map.width * 3 / 4)
            return range.filter { map.far[y * map.width + $0] }.count * 10 > range.count * 9
        }
        func isLine(column x: Int) -> Bool {
            let range = (map.height / 4)..<(map.height * 3 / 4)
            return range.filter { map.far[$0 * map.width + x] }.count * 10 > range.count * 9
        }
        let deepX = map.width / 4, deepY = map.height / 4
        let left = (0..<deepX).last { isLine(column: $0) }.map { $0 + 1 } ?? 0, right = (0..<deepX).last { isLine(column: map.width - 1 - $0) }.map { $0 + 1 } ?? 0
        let top = (0..<deepY).last { isLine(row: $0) }.map { $0 + 1 } ?? 0, bottom = (0..<deepY).last { isLine(row: map.height - 1 - $0) }.map { $0 + 1 } ?? 0
        // 切过的那边再多让一点，圆角、抗锯齿的残边也去掉。
        func more(_ cut: Int, _ size: Int) -> Int { cut == 0 ? 0 : cut + size / 20 }
        let x = more(left, map.width), y = more(top, map.height)
        return CGRect(x: Int(area.minX) + x, y: Int(area.minY) + y,
                      width: map.width - x - more(right, map.width), height: map.height - y - more(bottom, map.height))
    }

    /// 每个点是不是离底色够远。
    private struct Map {
        let width: Int, height: Int
        let far: [Bool]

        init?(_ pixels: [UInt8], width stride: Int, area: CGRect) {
            let left = Int(area.minX), top = Int(area.minY)
            width = Int(area.width)
            height = Int(area.height)
            guard left >= 0, top >= 0, width > 0, height > 0, left + width <= stride, (top + height) * stride * 4 <= pixels.count else { return nil }
            var counts = [Int](repeating: 0, count: 1 << 15)
            func at(_ x: Int, _ y: Int) -> Int { ((top + y) * stride + left + x) * 4 }
            for y in 0..<height {
                for x in 0..<width {
                    let i = at(x, y)
                    counts[Int(pixels[i] >> 3) << 10 | Int(pixels[i + 1] >> 3) << 5 | Int(pixels[i + 2] >> 3)] += 1
                }
            }
            let common = counts.indices.max { counts[$0] < counts[$1] } ?? 0
            let red = (common >> 10) * 8 + 4, green = ((common >> 5) & 31) * 8 + 4, blue = (common & 31) * 8 + 4
            var far = [Bool](repeating: false, count: width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let i = at(x, y)
                    far[y * width + x] = abs(Int(pixels[i]) - red) > 24 || abs(Int(pixels[i + 1]) - green) > 24 || abs(Int(pixels[i + 2]) - blue) > 24
                }
            }
            self.far = far
        }
    }
}
