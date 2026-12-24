import Foundation
import SceneKit
import simd

/// 算宠物轮廓、存盘（`PetSilhouette`）。存在系统缓存目录：被清掉了下次显示时再算一次。
enum PetSilhouetteStore {
    /// 模型在画面里怎么摆（PetModelView 取景的结果）。
    struct Framing {
        /// 场景 → 画面（0…1 的窗口坐标 × w）。
        let projection: simd_float4x4
        let orientation: simd_quatf
        let scale: Float
        let position: SIMD3<Float>
        /// 动作 → 离地高度（没有的用 position.y）。
        let lifts: [String: Float]
    }

    private static let queue = DispatchQueue(label: "com.baobox.pet.silhouette", qos: .utility)

    /// 读存好的；没有（或模型文件、取景变了）就在后台算一次并存下。在主线程交给 completion，算不出来给 nil。
    static func load(id: String, model url: URL, framing: Framing, completion: @escaping (PetSilhouette?) -> Void) {
        queue.async {
            let key = cacheKey(url, framing)
            let file = directory?.appendingPathComponent(id + ".plist")
            var result = file.flatMap { try? Data(contentsOf: $0) }
                .flatMap { try? PropertyListDecoder().decode(PetSilhouette.self, from: $0) }
            if result?.key != key {
                // 另读一份模型来算：正在显示的那份在渲染线程手里。
                result = (try? GLTFLoader.load(contentsOf: url, keepingOutline: true)).flatMap { make(key: key, model: $0, framing: framing) }
                if let result, let file { save(result, to: file) }
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func make(key: String, model: GLTFModel, framing: Framing) -> PetSilhouette? {
        guard let outline = model.outline else { return nil }
        var silhouette = PetSilhouette(key: key)
        let samples = 8
        for (name, clip) in model.clips {
            var position = framing.position
            position.y = framing.lifts[name] ?? position.y
            var place = simd_float4x4(framing.orientation)
            for i in 0..<3 { place[i] *= framing.scale }
            place.columns.3 = SIMD4(position, 1)
            let views = PetSilhouette.yaws.map {
                framing.projection * simd_float4x4(simd_quatf(angle: $0, axis: SIMD3<Float>(0, 1, 0))) * place
            }
            var faces = views.map { _ in PetSilhouette.empty }
            for k in 0..<samples {
                let vertices = outline.vertices(root: model.root, clip: clip, at: Double(k) / Double(samples))
                for (part, points) in zip(outline.parts, vertices) {
                    for (i, view) in views.enumerated() {
                        let flat = points.map { p -> SIMD2<Float> in
                            let q = view * SIMD4(p, 1)
                            return SIMD2(q.x, q.y) / max(q.w, 1e-3)
                        }
                        PetSilhouette.draw(points: flat, triangles: part.triangles, into: &faces[i])
                    }
                }
            }
            // 一格都没画上的（顶点算坏了）不要，免得整只点不到。
            if faces.allSatisfy({ $0 != PetSilhouette.empty }) { silhouette.masks[name] = faces }
        }
        return silhouette
    }

    private static func cacheKey(_ url: URL, _ framing: Framing) -> String {
        let info = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (info?[.size] as? NSNumber)?.intValue ?? 0
        let date = (info?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let q = framing.orientation.vector, p = framing.position
        return "1 \(url.lastPathComponent) \(size) \(Int(date)) "
            + [q.x, q.y, q.z, q.w, framing.scale, p.x, p.y, p.z].map { String(format: "%.4f", $0) }.joined(separator: " ")
    }

    private static var directory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.baobox.app/PetSilhouettes", isDirectory: true)
    }

    private static func save(_ silhouette: PetSilhouette, to file: URL) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(silhouette).write(to: file, options: .atomic)
        } catch {
            // 只是缓存：存不下就下次再算。
            PetLog.log.error("pet silhouette not cached: \(error.localizedDescription, privacy: .public)")
        }
    }
}
