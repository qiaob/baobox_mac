import QuartzCore
import SceneKit
import simd

/// 素材库的人形动作（docs/desktop-pet/MOTIONS.md）换成 VRM 片段：骨骼旋转直接套，位移和道具按胯高缩放。
/// 片段播的时候才采样（`GLTFClip.Source`）：八十多段一次全展开要占几十 MB。
enum VRMLibraryMotion {
    /// 片段除了骨骼动画以外的信息，都已换成这个角色的模型单位。
    struct Info {
        let reach: Float
        let top: Float
        let speed: Float?
        let props: [PetMotionLibrary.Prop]
        let clip: PetMotionLibrary.Clip
        let library: PetMotionLibrary
    }

    static let directory = Bundle.main.resourceURL?.appendingPathComponent("PetMotions", isDirectory: true)

    private static let anime = load("anime")
    private static let chibi = load("chibi")

    private static func load(_ name: String) -> PetMotionLibrary? {
        guard let url = directory?.appendingPathComponent(name + ".bin"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe), let library = PetMotionLibrary(data: data) else {
            PetLog.log.error("motion library \(name, privacy: .public) missing or unreadable")
            return nil
        }
        return library
    }

    /// 头占身高多少算 Q 版（动漫体型 0.14–0.19、Q 版 0.20 起）：Q 版那份动作的手臂绕开了大头，脚也按大脚校准过。
    private static let chibiHead: Float = 0.195

    /// 给这个角色的全部片段；资源读不到时是空的（用 App 自己的程序化动作）。
    static func clips(for rig: VRMRig) -> [String: GLTFClip] {
        guard let library = rig.body.headShare >= chibiHead ? chibi : anime else { return [:] }
        let ratio = rig.body.hipsHeight / library.hip
        var out: [String: GLTFClip] = [:]
        for clip in library.clips.values {
            let name = PetActs.replacements[clip.name] ?? clip.name
            let info = Info(reach: clip.reach * ratio, top: clip.top * ratio, speed: clip.speed.map { $0 * ratio },
                            props: clip.props ?? [], clip: clip, library: library)
            let source = GLTFClip.Source { [weak rig] in
                guard let rig else { return [] }
                return VRMMotion.makeClip(definition(clip, library: library, ratio: ratio), rig: rig).tracks
            }
            out[name] = GLTFClip(name: name, duration: clip.duration, source: source, motion: info)
        }
        return out
    }

    private static func definition(_ clip: PetMotionLibrary.Clip, library: PetMotionLibrary, ratio: Float) -> VRMMotion.Definition {
        let face = expressions[clip.name] ?? (PetActs.weapons.joined().contains(clip.name) ? ["angry": 0.35] : [:])
        return VRMMotion.Definition(name: clip.name, duration: clip.duration) { t in
            // makeClip 与打包时一样按 30 fps 等分，正好落在每一帧上。
            let frame = Int((t / clip.duration * Double(clip.frames - 1)).rounded())
            var pose = VRMPose()
            pose.rotations = library.rotations(clip, frame: frame)
            pose.hips = library.hips(clip, frame: frame) * ratio
            pose.expressions = face
            if clip.name == "Sing" { pose.expressions["aa"] = Float(0.35 + 0.35 * sin(t * 2 * .pi / 0.6)) }
            return pose
        }
    }

    /// 素材库只有骨骼动作，表情在这里配；没写的不动表情（照常眨眼）。
    private static let expressions: [String: [String: Float]] = [
        "Wave": ["happy": 0.7], "Bow": ["happy": 0.3], "Dance": ["happy": 0.8], "Cheer": ["happy": 0.9],
        "Nod": ["happy": 0.4], "Jump": ["happy": 0.8], "Clap": ["happy": 0.8], "Sing": ["happy": 0.4],
        "PlayGuitar": ["happy": 0.4], "EatBurger": ["happy": 0.4], "BaoQuan": ["happy": 0.3],
        "Victory": ["happy": 0.9], "Taunt": ["happy": 0.4],
        "HitReact": ["surprised": 0.7], "HitStomach": ["surprised": 0.6], "FallBack": ["surprised": 0.8],
        "GetUp": ["relaxed": 0.4],
    ]
}

/// 角色手里拿的东西：换片段时该拿的拿上、不该拿的收走。
final class VRMPropRack {
    private struct Held {
        let id: String
        let holder: SCNNode
        /// 出现 / 收走时缩放它（holder 的变换归动作管）。
        let inner: SCNNode
    }

    private let rig: VRMRig
    private let root: SCNNode
    private var held: [String: Held] = [:]

    init(rig: VRMRig, root: SCNNode) {
        self.rig = rig
        self.root = root
    }

    /// 播 `clip` 时该拿的东西。前后两段拿着同一样东西就接着拿。
    func show(for clip: GLTFClip, repeats: Float) {
        let props = clip.motion?.props ?? []
        guard !(props.isEmpty && held.isEmpty) else { return }
        let before = Set(held.values.map(\.id))
        var next: [String: Held] = [:]
        for prop in props {
            let key = prop.id + "|" + (prop.bone ?? "")
            guard let item = held[key] ?? make(prop) else { continue }
            if held[key] == nil, !before.contains(prop.id) { pop(item.inner, from: 0.01, to: 1) }
            next[key] = item
            place(item, prop: prop, clip: clip, repeats: repeats)
        }
        let after = Set(next.values.map(\.id))
        for (key, item) in held where next[key] == nil {
            guard !after.contains(item.id) else {
                item.holder.removeFromParentNode()
                continue
            }
            pop(item.inner, from: 1, to: 0.01)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { item.holder.removeFromParentNode() }
        }
        held = next
    }

    private func make(_ prop: PetMotionLibrary.Prop) -> Held? {
        guard let url = VRMLibraryMotion.directory?.appendingPathComponent("props/\(prop.id).glb"),
              let model = try? GLTFLoader.load(contentsOf: url) else {
            PetLog.log.error("prop \(prop.id, privacy: .public) missing or unreadable")
            return nil
        }
        let holder = SCNNode(), inner = SCNNode()
        inner.addChildNode(model.root)
        holder.addChildNode(inner)
        return Held(id: prop.id, holder: holder, inner: inner)
    }

    private func place(_ item: Held, prop: PetMotionLibrary.Prop, clip: GLTFClip, repeats: Float) {
        guard let info = clip.motion else { return }
        let ratio = rig.body.hipsHeight / info.library.hip
        // VRM 0.x 面朝 −Z：道具跟着转过去。
        let facing = rig.isVRM0 ? simd_quatf(angle: .pi, axis: SIMD3(0, 1, 0)) : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        let size = ratio * (prop.scale ?? 1)
        var animations: [CAAnimation] = []
        item.holder.removeAllAnimations()
        if let name = prop.bone, let bone = rig.bones[name], let p = prop.position, let q = prop.rotation {
            // 动作库的手骨静止时不带旋转；这个模型的手骨可能带，先转回去。
            let rest = (bone.parentWorldRest * bone.restLocal).inverse * facing
            let scale = bone.parentWorldScale * max(abs(bone.node.simdScale.y), 1e-4)
            if item.holder.parent !== bone.node { bone.node.addChildNode(item.holder) }
            item.holder.simdPosition = rest.act(SIMD3(p[0], p[1], p[2])) * ratio / scale
            item.holder.simdOrientation = rest * simd_quatf(ix: q[0], iy: q[1], iz: q[2], r: q[3])
            item.holder.simdScale = SIMD3(repeating: size / scale)
        } else {
            if item.holder.parent !== root { root.addChildNode(item.holder) }
            item.holder.simdScale = SIMD3(repeating: size)
            let path = (0..<info.clip.frames).compactMap { info.library.path(prop, in: info.clip, frame: $0) }
            guard let first = path.first else { return }
            item.holder.simdPosition = facing.act(first.position) * ratio
            item.holder.simdOrientation = facing * first.rotation
            let positions = path.map { step -> NSValue in
                let v = facing.act(step.position) * ratio
                return NSValue(scnVector3: SCNVector3(CGFloat(v.x), CGFloat(v.y), CGFloat(v.z)))
            }
            var previous = first.rotation
            let rotations = path.map { step -> NSValue in
                var q = step.rotation
                if simd_dot(previous.vector, q.vector) < 0 { q = simd_quatf(vector: -q.vector) }
                previous = q
                let v = (facing * q).vector
                return NSValue(scnVector4: SCNVector4(CGFloat(v.x), CGFloat(v.y), CGFloat(v.z), CGFloat(v.w)))
            }
            for (keyPath, values) in [("position", positions), ("orientation", rotations)] {
                let animation = CAKeyframeAnimation(keyPath: keyPath)
                animation.values = values
                animation.duration = clip.duration
                animations.append(animation)
            }
        }
        if let show = prop.show {
            // 拔剑：出鞘那一刻才有剑；射箭：放箭以后手里没有箭。
            let visible = CAKeyframeAnimation(keyPath: "opacity")
            let count = max(Int((clip.duration * 30).rounded()), 1)
            visible.values = (0..<count).map { i in
                let t = clip.duration * (Double(i) + 0.5) / Double(count)
                return NSNumber(value: show.contains { $0.count == 2 && t >= $0[0] && t <= $0[1] } ? 1 : 0)
            }
            visible.keyTimes = (0...count).map { NSNumber(value: Double($0) / Double(count)) }
            visible.calculationMode = .discrete
            visible.duration = clip.duration
            animations.append(visible)
        }
        guard !animations.isEmpty else { return }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = clip.duration
        group.repeatCount = repeats
        group.isRemovedOnCompletion = false
        group.fillMode = .forwards
        item.holder.addAnimation(group, forKey: "pet.prop")
    }

    private func pop(_ node: SCNNode, from: Float, to: Float) {
        node.simdScale = SIMD3(repeating: from)
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.14
        node.simdScale = SIMD3(repeating: to)
        SCNTransaction.commit()
    }
}
