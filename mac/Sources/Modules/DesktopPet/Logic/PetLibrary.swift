import Foundation

/// 3D 素材库（github.com/qiaob/3d-resources）里的模型装成宠物形象：认路径 / 链接、在清单里找、写 pet.json。
/// 只有纯逻辑，下载安装在 `PetLibraryStore`。设计见 docs/desktop-pet/LIBRARY.md。
enum PetLibrary {
    static let owner = "qiaob"
    static let repo = "3d-resources"
    /// 设置里「生物」「角色」两个链接：GitHub 上的文件夹，点进哪个，地址栏的网址就能直接粘贴来装。
    /// （素材网页把建筑、道具也列在一起，看不出哪些能装、该复制什么。）
    static let creaturesURL = URL(string: "https://github.com/qiaob/3d-resources/tree/main/game/creatures")!
    static let charactersURL = URL(string: "https://github.com/qiaob/3d-resources/tree/main/game/characters")!
    /// 按顺序尝试：GitHub 原始文件 → jsDelivr。跟着 main 走，再装一次就是最新的。
    static let mirrors = [
        "https://raw.githubusercontent.com/qiaob/3d-resources/main/",
        "https://cdn.jsdelivr.net/gh/qiaob/3d-resources@main/",
    ]
    static let catalogPath = "catalog.json"
    /// 装好的形象文件夹名前缀，免得和内置 / 可下载的形象（fox、panda…）撞名。
    static let folderPrefix = "3dr-"

    enum Failure: Error, Equatable {
        /// 不是这个仓库的链接。
        case otherSource
        case notFound
        /// 有这个模型，但不是会动的生物 / 角色（道具、建筑、单独的动作库…）。
        case notAnimated
        /// 下载的文件不完整 / 读不出来。
        case unreadable
    }

    /// 用户给的东西指向哪儿。
    enum Reference: Equatable {
        /// 仓库里的路径：文件夹或其中的文件。
        case path(String)
        /// 素材网页 `#` 后面的编号（模型或资源的）。
        case id(String)
    }

    // MARK: - 认路径 / 链接

    static func parse(_ text: String) throws -> Reference {
        var input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        input = input.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`<>"))
        guard !input.isEmpty else { throw Failure.notFound }
        let hosts = ["github.com", "www.github.com", "raw.githubusercontent.com", "cdn.jsdelivr.net", "qiaob.github.io"]
        if let first = input.split(separator: "/").first, hosts.contains(first.lowercased()) { input = "https://" + input }
        if let scheme = input.range(of: "://") {
            if input[..<scheme.lowerBound].lowercased() != "file" { return try parseURL(input) }
            input = String(input[scheme.upperBound...])
            input = input.removingPercentEncoding ?? input
        }
        // 本机克隆里的路径也认：只留仓库文件夹后面那段。
        if let range = input.range(of: "/\(repo)/", options: [.backwards, .caseInsensitive]) {
            input = String(input[range.upperBound...])
        } else if input.lowercased().hasPrefix("\(repo)/") {
            input = String(input.dropFirst(repo.count + 1))
        }
        let parts = components(input)
        guard let only = parts.first else { throw Failure.notFound }
        return parts.count == 1 ? .id(only) : .path(parts.joined(separator: "/"))
    }

    private static func parseURL(_ text: String) throws -> Reference {
        // 直接从浏览器复制的链接可能带没转义的中文，URLComponents 认不了就先转义。
        guard let url = URLComponents(string: text)
                ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap({ URLComponents(string: $0) }),
              let host = url.host?.lowercased() else { throw Failure.otherSource }
        var parts = components(url.path)
        func drop(_ wanted: String) throws {
            guard let first = parts.first, first.lowercased() == wanted else { throw Failure.otherSource }
            parts.removeFirst()
        }
        func dropBranch() {
            if parts.starts(with: ["refs", "heads"]) { parts.removeFirst(2) }
            if !parts.isEmpty { parts.removeFirst() }
        }
        switch host {
        case "github.com", "www.github.com":
            try drop(owner)
            try drop(repo)
            guard let kind = parts.first, ["tree", "blob", "raw"].contains(kind) else { throw Failure.notFound }
            parts.removeFirst()
            dropBranch()
        case "raw.githubusercontent.com":
            try drop(owner)
            try drop(repo)
            dropBranch()
        case "cdn.jsdelivr.net":
            try drop("gh")
            try drop(owner)
            guard let first = parts.first?.lowercased(), first == repo || first.hasPrefix(repo + "@") else {
                throw Failure.otherSource
            }
            parts.removeFirst()
        case "\(owner).github.io":
            try drop(repo)
            // 网页：#alpaca；角色预览页：#xiaoyu/base/Idle，第一段是资源编号。
            if let id = (url.fragment ?? "").split(separator: "/").first { return .id(String(id)) }
        default:
            throw Failure.otherSource
        }
        guard !parts.isEmpty else { throw Failure.notFound }
        return .path(parts.joined(separator: "/"))
    }

    private static func components(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init).filter { $0 != "." }
    }

    // MARK: - 清单

    /// 清单（catalog.json）里的一个模型，只取用得到的字段。
    struct Entry: Decodable {
        struct File: Decodable {
            var path: String
            var size: Int64?
        }

        var id: String
        var name: String
        var dir: String
        /// 网页预览用的 GLB。
        var file: String
        var size: Int64?
        var animations: [String]?
        /// 作者指定的默认动作。
        var animation: String?
        var files: [File]?
    }

    /// 坏的条目跳过，不影响其余的。
    static func decodeCatalog(_ data: Data) throws -> [Entry] {
        struct Lenient: Decodable {
            let entry: Entry?
            init(from decoder: Decoder) throws { entry = try? Entry(from: decoder) }
        }
        return try JSONDecoder().decode([Lenient].self, from: data).compactMap(\.entry)
    }

    /// 能当宠物的一个模型。
    struct Model: Equatable, Identifiable {
        let id: String
        let name: String
        /// 仓库里的路径。
        let file: String
        let size: Int64
        /// 待机 / 走路用哪个动作；VRM 是空的（动作由 App 生成）。
        let idle: String?
        let walk: String?

        var folder: String { PetLibrary.folderPrefix + id }
        /// 装到本机后的文件名。
        var localFile: String { "model." + (file as NSString).pathExtension.lowercased() }
    }

    /// 指向的地方有哪些能当宠物的模型（角色有动漫 / Q 版，会有好几个）；一个都没有时抛错。
    static func models(for reference: Reference, in catalog: [Entry]) throws -> [Model] {
        var found: [Entry]
        switch reference {
        case .id(let id):
            let id = id.lowercased()
            found = catalog.filter { $0.id.lowercased() == id }
            if found.isEmpty { found = catalog.filter { ($0.dir as NSString).lastPathComponent.lowercased() == id } }
        case .path(let path):
            let path = path.lowercased()
            found = catalog.filter { path == $0.dir.lowercased() || path.hasPrefix($0.dir.lowercased() + "/") }
            // 指到了具体的模型文件（.glb / .vrm / .fbx 都算）：只要那一个。
            let named = found.filter { stem($0.file).lowercased() == stem(path) }
            if !named.isEmpty { found = named }
        }
        guard !found.isEmpty else { throw Failure.notFound }
        let usable = found.compactMap(model)
        guard !usable.isEmpty else { throw Failure.notAnimated }
        return usable
    }

    private static func model(_ entry: Entry) -> Model? {
        // 编号要拿来当文件夹名。
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        // 动作库（game/animations）是给别的角色套用的一堆动作，不是角色。
        guard !entry.dir.hasPrefix("game/animations/"), !entry.id.isEmpty, entry.id.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        // 角色的 GLB 是没有动作的白模，同名的 VRM 才动得起来。
        if let vrm = entry.files?.first(where: {
            ($0.path as NSString).pathExtension.lowercased() == "vrm" && stem($0.path) == stem(entry.file)
        }) {
            return Model(id: entry.id, name: entry.name, file: vrm.path, size: vrm.size ?? 0, idle: nil, walk: nil)
        }
        guard let animations = entry.animations, !animations.isEmpty,
              (entry.file as NSString).pathExtension.lowercased() == "glb" else { return nil }
        let clips = clips(animations: animations, preferred: entry.animation)
        return Model(id: entry.id, name: entry.name, file: entry.file, size: entry.size ?? 0, idle: clips.idle, walk: clips.walk)
    }

    private static func stem(_ path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// 待机、走路用哪个动作。其余状态（来通知、睡觉…）App 按动作名猜得到，不用写。
    /// 不会走的用别的挪法代替：飘、爬、跳、飞、游；都没有的走路时照样做待机的动作。
    static func clips(animations: [String], preferred: String?) -> (idle: String?, walk: String?) {
        func pick(_ names: [String]) -> String? {
            names.lazy.compactMap { name in animations.first { $0.lowercased() == name } }.first
        }
        let idle = pick(["idle"]) ?? preferred.flatMap { animations.contains($0) ? $0 : nil }
            ?? pick(["fly", "swim", "glide"]) ?? animations.first
        let walk = pick(["walk", "walk_side", "move", "crawl", "slither", "hop", "fly_forward", "swim", "run", "glide", "fly"]) ?? idle
        return (idle, walk)
    }

    // MARK: - 装到本机

    /// 形象文件夹里的 pet.json。
    static func manifest(for model: Model) throws -> Data {
        var json: [String: Any] = ["name": model.name, "model": model.localFile, "library": model.id]
        var clips: [String: String] = [:]
        if let idle = model.idle { clips["idle"] = idle }
        if let walk = model.walk { clips["walk"] = walk }
        if !clips.isEmpty { json["clips"] = clips }
        return try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
    }

    /// 装好的一个（设置页列表）。
    struct Installed: Equatable, Identifiable {
        /// 形象文件夹名，也是形象编号。
        let id: String
        let name: String
        let size: Int64
    }

    static func installed(in directory: URL) -> [Installed] {
        struct Manifest: Decodable {
            var name: String?
            var model: String?
        }
        let fm = FileManager.default
        let folders = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasPrefix(folderPrefix) }.sorted()
        return folders.compactMap { folder in
            let dir = directory.appendingPathComponent(folder, isDirectory: true)
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("pet.json")),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data), let model = manifest.model,
                  let attributes = try? fm.attributesOfItem(atPath: dir.appendingPathComponent(model).path) else { return nil }
            return Installed(id: folder, name: manifest.name ?? folder, size: (attributes[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    /// 是不是一个完整的 GLB / VRM：文件头里写着总长度，下载断在半路就对不上。
    static func isCompleteGLB(_ data: Data) -> Bool {
        guard data.count >= 20 else { return false }
        let head = [UInt8](data.prefix(12))
        let length = Int(head[8]) | Int(head[9]) << 8 | Int(head[10]) << 16 | Int(head[11]) << 24
        return head[0...3].elementsEqual(Array("glTF".utf8)) && length == data.count
    }
}
