import Foundation
import simd

/// 宠物身子的轮廓：每个动作 × 每个朝向一张 48 × 48 的格子图，点击只认画了身子的格子（docs/desktop-pet/INTERACTION.md）。
/// 形象第一次显示时在后台算一次、存盘，之后只查表。
struct PetSilhouette: Codable, Equatable {
    static let size = 48
    /// 宠物会朝向的几个角度（PetModelView.finishFrame 里定的）：正对、斜着待机、侧身走路。
    static let yaws: [Float] = [-.pi / 2, -0.45, 0, 0.45, .pi / 2]

    /// 一张格子图：第 0 行在最下面，每行一个数，第 x 位 = 第 x 列。
    typealias Mask = [UInt64]
    static let empty = Mask(repeating: 0, count: size)

    /// 是哪个模型文件、按什么取景算的；对不上就重算。
    let key: String
    /// 动作名 → 与 `yaws` 一一对应的格子图。
    var masks: [String: [Mask]] = [:]

    /// (x, y) 是窗口里的位置（0…1，左下角为原点）。四周多认一格（约窗口的 2%），细腿、尾巴好点一些。
    /// 没有这个动作的轮廓返回 nil。
    func contains(x: Double, y: Double, clip: String, yaw: Float) -> Bool? {
        guard let faces = masks[clip], faces.count == Self.yaws.count, x.isFinite, y.isFinite, !yaw.isNaN,
              let face = Self.yaws.indices.min(by: { abs(Self.yaws[$0] - yaw) < abs(Self.yaws[$1] - yaw) }) else { return nil }
        guard (0...1).contains(x), (0...1).contains(y) else { return false }
        let mask = faces[face]
        let column = Int(x * Double(Self.size)), row = Int(y * Double(Self.size))
        let near: UInt64 = column == 0 ? 0b11 : 0b111 << UInt64(column - 1)
        return (row - 1...row + 1).contains { mask.indices.contains($0) && mask[$0] & near != 0 }
    }

    /// 把一批三角面画进格子图（坐标 0…1，左下角为原点）：顶点所在的格子，和中心落在三角面里的格子。
    static func draw(points: [SIMD2<Float>], triangles: [UInt32], into mask: inout Mask) {
        let n = Float(size)
        func mark(_ x: Int, _ y: Int) {
            if x >= 0, x < size, y >= 0, y < size { mask[y] |= 1 << UInt64(x) }
        }
        var t = 0
        while t + 2 < triangles.count {
            defer { t += 3 }
            let a = points[Int(triangles[t])] * n, b = points[Int(triangles[t + 1])] * n, c = points[Int(triangles[t + 2])] * n
            let lo = simd_min(simd_min(a, b), c), hi = simd_max(simd_max(a, b), c)
            // 画面外的、算坏了的（无穷大、非数）不画。
            guard lo.x < n, lo.y < n, hi.x >= 0, hi.y >= 0, (hi - lo).max() < 1e5 else { continue }
            for p in [a, b, c] { mark(Int(p.x.rounded(.down)), Int(p.y.rounded(.down))) }
            let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            guard area != 0 else { continue }
            let (x0, x1) = (max(Int(lo.x), 0), min(Int(hi.x), size - 1)), (y0, y1) = (max(Int(lo.y), 0), min(Int(hi.y), size - 1))
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 {
                for x in x0...x1 {
                    let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                    func side(_ u: SIMD2<Float>, _ v: SIMD2<Float>) -> Bool {
                        ((v.x - u.x) * (p.y - u.y) - (v.y - u.y) * (p.x - u.x)) * area >= 0
                    }
                    if side(a, b), side(b, c), side(c, a) { mark(x, y) }
                }
            }
        }
    }
}
