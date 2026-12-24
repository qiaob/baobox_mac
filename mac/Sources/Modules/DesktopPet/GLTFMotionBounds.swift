import Foundation
import QuartzCore
import SceneKit
import simd

/// 一个外框（最低 / 最高的角）。
struct GLTFBounds {
    var lo: SIMD3<Float>
    var hi: SIMD3<Float>

    func union(_ other: GLTFBounds) -> GLTFBounds {
        GLTFBounds(lo: simd_min(lo, other.lo), hi: simd_max(hi, other.hi))
    }

    /// 转一下（模型正面修正）之后的外框。
    func rotated(_ rotation: simd_quatf) -> GLTFBounds {
        var result = GLTFBounds(lo: SIMD3(repeating: .infinity), hi: SIMD3(repeating: -.infinity))
        for i in 0..<8 {
            let p = rotation.act(SIMD3(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z))
            result = result.union(GLTFBounds(lo: p, hi: p))
        }
        return result
    }
}

/// 网格顶点的抽样 + 蒙皮数据：量动作播放时模型实际占多大用（docs/desktop-pet/LIBRARY.md §5）。
/// SceneKit 的包围盒只看静止姿势，会飞的动物一播动作整个身子就抬到盒子外面去了。
struct GLTFOutline {
    struct Part {
        let bones: [SCNNode]
        let inverseBinds: [simd_float4x4]
        let positions: [SIMD3<Float>]
        /// 每个顶点四个关节 / 权重。
        let joints: [SIMD4<UInt16>]
        let weights: [SIMD4<Float>]
        /// 三角面（`positions` 的下标）；只有顶点没抽样时才有。
        var triangles: [UInt32] = []
    }

    /// 一个图元最多抽这么多个顶点：外形量个大概就够。
    static let maxVertices = 600

    var parts: [Part] = []

    /// 片段播放时的外框（模型根的坐标系），均匀取几帧。没有可量的顶点返回 nil。
    /// 只读节点的静止变换和关键帧，不碰正在播的动画；模型还没交给渲染时可以在后台线程调用。
    func bounds(root: SCNNode, clip: GLTFClip, samples: Int = 8) -> GLTFBounds? {
        var lo = SIMD3<Float>(repeating: .infinity)
        var hi = SIMD3<Float>(repeating: -.infinity)
        for k in 0..<max(samples, 1) {
            for q in vertices(root: root, clip: clip, at: Double(k) / Double(max(samples, 1))).joined() {
                lo = simd_min(lo, q)
                hi = simd_max(hi, q)
            }
        }
        guard lo.x <= hi.x, (hi - lo).max() < 1e6 else { return nil }
        return GLTFBounds(lo: lo, hi: hi)
    }

    /// 片段播到 `progress`（0…1）时每个部分各顶点的位置（模型根的坐标系），与 `parts` 一一对应。
    func vertices(root: SCNNode, clip: GLTFClip, at progress: Double) -> [[SIMD3<Float>]] {
        let locals = Self.locals(of: clip, at: progress)
        var worlds: [ObjectIdentifier: simd_float4x4] = [:]
        func world(_ node: SCNNode) -> simd_float4x4 {
            if node === root { return matrix_identity_float4x4 }
            let key = ObjectIdentifier(node)
            if let known = worlds[key] { return known }
            let local = locals[key] ?? node.simdTransform
            let result = node.parent.map { simd_mul(world($0), local) } ?? local
            worlds[key] = result
            return result
        }
        return parts.map { part in
            let matrices = zip(part.bones, part.inverseBinds).map { simd_mul(world($0), $1) }
            return part.positions.indices.map { v in
                let p = SIMD4(part.positions[v], 1)
                var sum = SIMD4<Float>.zero
                for j in 0..<4 where part.weights[v][j] > 0 {
                    sum += part.weights[v][j] * simd_mul(matrices[Int(part.joints[v][j])], p)
                }
                return SIMD3(sum.x, sum.y, sum.z)
            }
        }
    }

    /// 片段播到 `progress`（0…1）时，被它驱动的节点的局部变换。
    private static func locals(of clip: GLTFClip, at progress: Double) -> [ObjectIdentifier: simd_float4x4] {
        var result: [ObjectIdentifier: simd_float4x4] = [:]
        for track in clip.tracks {
            var position = track.node.simdPosition
            var orientation = track.node.simdOrientation
            var scale = track.node.simdScale
            for case let animation as CAKeyframeAnimation in track.animations {
                guard let (a, b, t) = keys(of: animation, at: progress) else { continue }
                switch animation.keyPath {
                case "position": position = simd_mix(vector3(a), vector3(b), SIMD3(repeating: t))
                case "scale": scale = simd_mix(vector3(a), vector3(b), SIMD3(repeating: t))
                case "orientation": orientation = simd_slerp(quaternion(a), quaternion(b), t)
                default: break
                }
            }
            var m = simd_float4x4(orientation)
            m.columns.0 *= scale.x
            m.columns.1 *= scale.y
            m.columns.2 *= scale.z
            m.columns.3 = SIMD4(position, 1)
            result[ObjectIdentifier(track.node)] = m
        }
        return result
    }

    private static func keys(of animation: CAKeyframeAnimation, at progress: Double) -> (NSValue, NSValue, Float)? {
        guard let values = animation.values as? [NSValue], let times = animation.keyTimes,
              values.count == times.count, let first = values.first, let last = values.last else { return nil }
        guard let next = times.firstIndex(where: { $0.doubleValue > progress }) else { return (last, last, 0) }
        guard next > 0 else { return (first, first, 0) }
        let (from, to) = (times[next - 1].doubleValue, times[next].doubleValue)
        let t = animation.calculationMode == .discrete ? 0 : (progress - from) / max(to - from, 1e-9)
        return (values[next - 1], values[next], Float(t))
    }

    private static func vector3(_ value: NSValue) -> SIMD3<Float> {
        let v = value.scnVector3Value
        return SIMD3(Float(v.x), Float(v.y), Float(v.z))
    }

    private static func quaternion(_ value: NSValue) -> simd_quatf {
        let v = value.scnVector4Value
        return simd_quatf(ix: Float(v.x), iy: Float(v.y), iz: Float(v.z), r: Float(v.w)).normalized
    }
}
