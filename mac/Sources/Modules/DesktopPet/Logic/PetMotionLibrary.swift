import Foundation
import simd

/// 素材库的人形动作（docs/desktop-pet/MOTIONS.md）：读 `mac/scripts/motions/build_library.py` 打的包。
/// 文件是内存映射的，播哪段才取哪段的帧；格式见脚本里的 `pack`。
struct PetMotionLibrary {
    /// 手上（或身前）拿的东西。位置单位是动作库的米，朝向 = 人物面朝 +Z。
    struct Prop: Decodable, Equatable {
        let id: String
        var scale: Float?
        /// 挂在哪根手骨上，相对它的位置和旋转（xyzw）。没有 = 按 `path` 在身前走。
        var bone: String?
        var position: [Float]?
        var rotation: [Float]?
        /// 逐帧的位置 + 旋转（7 个 float32）在数据里的偏移。
        var path: Int?
        /// 只在这几段时间里拿着（拔剑之前、箭射出去以后没有）。
        var show: [[Double]]?
    }

    struct Clip: Decodable {
        let name: String
        let duration: Double
        /// 帧数，首尾两帧正好在 0 和 duration。
        let frames: Int
        let hips: Int
        /// 骨骼 → [偏移, 帧数]；1 帧 = 整段不变。没写的骨骼 = 静止朝向。
        let bones: [String: [Int]]
        /// 连人带手里的东西离中线最远多远、最高多高（米，已按透视放大）。
        let reach: Float
        let top: Float
        /// 走 / 跑：每秒前进多少米。
        var speed: Float?
        var props: [Prop]?
    }

    private struct Header: Decodable {
        let version: Int
        let hip: Float
        let clips: [Clip]
    }

    /// 动作库身体的胯高（米）：位移按「角色胯高 ÷ 它」缩放。
    let hip: Float
    let clips: [String: Clip]
    private let data: Data
    private let base: Int

    /// 任何一段的数据越界就整个不要（文件坏了）。
    init?(data: Data) {
        guard data.count > 8, data.prefix(4) == Data("BXMO".utf8) else { return nil }
        let size = Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) })
        guard size <= data.count - 8,
              let header = try? JSONDecoder().decode(Header.self, from: data.subdata(in: 8..<(8 + size))),
              header.version == 1, header.hip > 0 else { return nil }
        let base = 8 + size, room = data.count - base
        for clip in header.clips {
            guard clip.frames > 1, clip.duration > 0, clip.hips >= 0, clip.hips + clip.frames * 12 <= room,
                  clip.bones.values.allSatisfy({
                      $0.count == 2 && $0[0] >= 0 && ($0[1] == 1 || $0[1] == clip.frames) && $0[0] + $0[1] * 8 <= room
                  }),
                  (clip.props ?? []).allSatisfy({ prop in
                      if let path = prop.path { return path >= 0 && path + clip.frames * 28 <= room }
                      return prop.bone != nil && prop.position?.count == 3 && prop.rotation?.count == 4
                  }) else { return nil }
        }
        hip = header.hip
        clips = Dictionary(header.clips.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        self.data = data
        self.base = base
    }

    /// 某一帧全部骨骼的旋转（规范化空间，相对父骨骼）。
    func rotations(_ clip: Clip, frame: Int) -> [String: simd_quatf] {
        data.withUnsafeBytes { raw in
            clip.bones.mapValues { track in
                let at = base + track[0] + (track[1] == 1 ? 0 : min(max(frame, 0), clip.frames - 1)) * 8
                func part(_ i: Int) -> Float { Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: at + i * 2, as: Int16.self))) }
                return simd_normalize(simd_quatf(ix: part(0), iy: part(1), iz: part(2), r: part(3)))
            }
        }
    }

    /// 某一帧 hips 相对静止位置的位移（动作库的米）。
    func hips(_ clip: Clip, frame: Int) -> SIMD3<Float> {
        let v = floats(at: clip.hips + min(max(frame, 0), clip.frames - 1) * 12, count: 3)
        return SIMD3(v[0], v[1], v[2])
    }

    /// 道具沿轨迹走的某一帧。
    func path(_ prop: Prop, in clip: Clip, frame: Int) -> (position: SIMD3<Float>, rotation: simd_quatf)? {
        guard let path = prop.path else { return nil }
        let v = floats(at: path + min(max(frame, 0), clip.frames - 1) * 28, count: 7)
        return (SIMD3(v[0], v[1], v[2]), simd_normalize(simd_quatf(ix: v[3], iy: v[4], iz: v[5], r: v[6])))
    }

    private func floats(at offset: Int, count: Int) -> [Float] {
        data.withUnsafeBytes { raw in
            (0..<count).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base + offset + $0 * 4, as: UInt32.self))) }
        }
    }
}
