import Foundation

// MARK: - JSON 文件读-改-写工具

/// 对任意用户 JSON 文件（settings.json / .claude.json）的安全读-改-写。
/// 只基于 `JSONSerialization`（`[String: Any]`），保留全部未知字段；写前把原文件复制为
/// `<name>.baobox.bak`（每次覆盖）。**读写可能是几 MB，一律在后台线程调用。**
enum ClaudeJSONFile {

    /// 读取为字典；文件不存在或非法 → 空字典（决不 crash）。
    static func load(_ url: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else {
            return [:]
        }
        return dict
    }

    /// 覆盖写入。写前备份，序列化用稳定选项（利于 diff）。
    static func write(_ dict: [String: Any], to url: URL) throws {
        let fm = FileManager.default
        // 备份：`settings.json` → `settings.json.baobox.bak`；`.claude.json` → `.claude.json.baobox.bak`。
        if fm.fileExists(atPath: url.path) {
            let backup = url.appendingPathExtension("baobox.bak")
            try? fm.removeItem(at: backup)
            try? fm.copyItem(at: url, to: backup)
        }
        // 确保父目录存在。
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(
            withJSONObject: dict,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try data.write(to: url)
    }

    /// 要改了再写回去的读法：没有文件或空文件按空配置算；有内容却读不懂就抛错，不然写回去等于把用户的配置冲掉。
    private static func loadForEditing(_ url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard let data = try? Data(contentsOf: url) else { throw UnreadableConfigFile(path: url.path) }
        if String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [:] }
        guard let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw UnreadableConfigFile(path: url.path) }
        return dict
    }

    /// 读 → 变换 → 写回。变换闭包是纯函数，只动自己的键。
    static func mutate(_ url: URL, _ transform: (inout [String: Any]) -> Void) throws {
        var dict = try loadForEditing(url)
        transform(&dict)
        try write(dict, to: url)
    }
}

/// 文件在、有内容，但读不懂：不写它。
struct UnreadableConfigFile: Error {
    let path: String
}
