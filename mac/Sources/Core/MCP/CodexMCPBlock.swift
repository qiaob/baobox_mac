import Foundation

/// `~/.codex/config.toml` 里我们那一段 `[mcp_servers.<名>]` 的增删（纯文本，块级；不碰别的内容）。
enum CodexMCPBlock {
    /// 去掉 `[mcp_servers.<名>]` 和它的子段（`[mcp_servers.<名>.http_headers]`），到下一个别人的段头或文件尾为止。
    static func removing(_ name: String, from text: String) -> String {
        let header = "[mcp_servers.\(name)]"
        let childPrefix = "[mcp_servers.\(name)."
        var out: [String] = []
        var skipping = false
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                skipping = trimmed == header || trimmed.hasPrefix(childPrefix)
            }
            if !skipping { out.append(line) }
        }
        return out.joined(separator: "\n")
    }

    /// 先去掉旧的，再在文件尾接一段新的。
    static func adding(_ name: String, url: String, headers: [String: String], to text: String) -> String {
        var text = removing(name, from: text)
        if !text.hasSuffix("\n") && !text.isEmpty { text += "\n" }
        text += "\n[mcp_servers.\(name)]\nurl = \(quoted(url))\n"
        if !headers.isEmpty {
            text += "\n[mcp_servers.\(name).http_headers]\n"
            for key in headers.keys.sorted() { text += "\(key) = \(quoted(headers[key] ?? ""))\n" }
        }
        return text
    }

    private static func quoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
