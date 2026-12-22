import Foundation

/// `~/.codex/config.toml` 里 `[mcp_servers.<名>]` 段的增删（纯文本，块级；不碰别的内容）。
enum CodexMCPBlock {
    /// 去掉 `[mcp_servers.<名>]` 和它的子段（`[mcp_servers.<名>.http_headers]`），到下一个别人的段头或文件尾为止。
    /// 紧挨着下一个段头（或文件尾）的注释多半是写给后面的，留着。
    static func removing(_ name: String, from text: String) -> String {
        var out: [String] = []
        var skipping = false
        /// 跳过时攒着的、还不知道归谁的注释和空行。
        var pending: [String] = []
        func keepPending() {
            if let first = pending.firstIndex(where: { !trim($0).isEmpty }) { out += pending[first...] }
            pending = []
        }
        for line in lines(text) {
            if let path = headerPath(line) {
                let ours = path.count >= 2 && path[0] == "mcp_servers" && path[1] == name
                if skipping, !ours { keepPending() }
                skipping = ours
                pending = []
                if ours { continue }
            }
            guard skipping else {
                out.append(line)
                continue
            }
            let trimmed = trim(line)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { pending.append(line) } else { pending = [] }
        }
        if skipping { keepPending() }
        return out.joined(separator: "\n")
    }

    /// 先去掉旧的，再在文件尾接一段新的。
    static func adding(_ name: String, url: String, headers: [String: String], to text: String) -> String {
        var text = removing(name, from: text)
        if let last = text.utf8.last, last != 10 { text += "\n" }
        text += "\n[mcp_servers.\(name)]\nurl = \(quoted(url))\n"
        if !headers.isEmpty {
            text += "\n[mcp_servers.\(name).http_headers]\n"
            for key in headers.keys.sorted() { text += "\(key) = \(quoted(headers[key] ?? ""))\n" }
        }
        return text
    }

    /// 段头的各级名字：`[a."b.c".d] # 注释` → `["a", "b.c", "d"]`；不是段头返回 nil。`[[a]]` 也认。
    static func headerPath(_ line: String) -> [String]? {
        var rest = Substring(trim(line))
        guard rest.first == "[" else { return nil }
        rest = rest.dropFirst()
        let isArray = rest.first == "["
        if isArray { rest = rest.dropFirst() }
        var path: [String] = []
        while true {
            rest = rest.drop { $0 == " " || $0 == "\t" }
            var key = ""
            if let quote = rest.first, quote == "\"" || quote == "'" {
                rest = rest.dropFirst()
                while let character = rest.first, character != quote {
                    rest = rest.dropFirst()
                    if character == "\\", quote == "\"", let escaped = rest.first {
                        key.append(escaped)
                        rest = rest.dropFirst()
                    } else {
                        key.append(character)
                    }
                }
                guard rest.first == quote else { return nil }
                rest = rest.dropFirst()
            } else {
                let bare = rest.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
                guard !bare.isEmpty else { return nil }
                key = String(bare)
                rest = rest.dropFirst(bare.count)
            }
            path.append(key)
            rest = rest.drop { $0 == " " || $0 == "\t" }
            if rest.first == "." {
                rest = rest.dropFirst()
                continue
            }
            let close = isArray ? "]]" : "]"
            guard rest.hasPrefix(close) else { return nil }
            rest = rest.dropFirst(close.count).drop { $0 == " " || $0 == "\t" }
            return rest.isEmpty || rest.first == "#" ? path : nil
        }
    }

    /// 按 \n 切；CRLF 的 \r 留在行尾，拼回去原样不变（Swift 把 \r\n 当一个字符，不能直接按字符切）。
    private static func lines(_ text: String) -> [String] {
        text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func trim(_ line: String) -> String { line.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func quoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
