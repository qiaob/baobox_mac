import Foundation

/// 把 Baobox 的一个本地 MCP 服务写进 AI 客户端的配置文件（网络抓包、AI 指引共用）。全部在后台线程调（读写文件）。
/// 只动自己那一条，保留其余内容；写前备份同名 `.baobox.bak`。
struct MCPClientRegistration {
    enum Client: String, CaseIterable, Identifiable {
        case claudeCode = "claude-code"
        case codex
        case cursor

        var id: String { rawValue }

        /// 品牌名，不翻译。
        var title: String {
            switch self {
            case .claudeCode: return "Claude Code"
            case .codex: return "Codex"
            case .cursor: return "Cursor"
            }
        }

        /// 这台机器上有它的配置目录。查磁盘，后台线程调。
        var isInstalled: Bool {
            switch self {
            case .claudeCode: return ClaudeEnv.isInstalled
            case .codex: return CodexEnv.isInstalled
            case .cursor:
                return FileManager.default.fileExists(
                    atPath: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cursor").path)
            }
        }
    }

    /// 配置里的服务器名。
    let name: String
    let url: String
    /// 随每个请求带的头（令牌）；空 = 不写。
    var headers: [String: String] = [:]

    func isRegistered(in client: Client) -> Bool {
        switch client {
        case .claudeCode: return ClaudeEnv.mcpServers().contains { $0.name == name }
        case .codex: return CodexEnv.mcpServers().contains { $0.name == name }
        case .cursor:
            guard let root = try? Self.cursorConfig(), let servers = root["mcpServers"] as? [String: Any] else { return false }
            return servers[name] != nil
        }
    }

    func register(in client: Client) throws {
        switch client {
        case .claudeCode:
            // `~/.claude.json` 顶层 mcpServers，复用 ClaudeEnv 的安全读改写。
            var config: [String: Any] = ["type": "http", "url": url]
            if !headers.isEmpty { config["headers"] = headers }
            try ClaudeEnv.setMCPServer(name: name, config: config)
        case .codex:
            let text = try Self.codexConfig() ?? ""
            try Self.write(Data(CodexMCPBlock.adding(name, url: url, headers: headers, to: text).utf8),
                           to: CodexEnv.configFile)
        case .cursor:
            var root = try Self.cursorConfig()
            var servers = root["mcpServers"] as? [String: Any] ?? [:]
            servers[name] = headers.isEmpty ? ["url": url] : ["url": url, "headers": headers] as [String: Any]
            root["mcpServers"] = servers
            try Self.writeCursor(root)
        }
    }

    func unregister(from client: Client) throws {
        switch client {
        case .claudeCode:
            try ClaudeEnv.removeMCPServer(name: name)
        case .codex:
            guard let text = try Self.codexConfig() else { return }
            try Self.write(Data(CodexMCPBlock.removing(name, from: text).utf8), to: CodexEnv.configFile)
        case .cursor:
            var root = try Self.cursorConfig()
            guard var servers = root["mcpServers"] as? [String: Any], servers[name] != nil else { return }
            servers.removeValue(forKey: name)
            root["mcpServers"] = servers
            try Self.writeCursor(root)
        }
    }

    // MARK: - 文件

    /// 文件在但读不懂：不写，免得把用户的配置冲掉。
    private struct UnreadableConfig: LocalizedError {
        let path: String
        var errorDescription: String? { L("mcp.register.unreadable \(path)") }
    }

    /// 没有这个文件返回 nil；有但读不出来就抛错。
    private static func codexConfig() throws -> String? {
        let url = CodexEnv.configFile
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw UnreadableConfig(path: url.path) }
        return text
    }

    /// Cursor 全局 MCP 配置（`~/.cursor/mcp.json`）。没有或空文件按空配置算；有内容但不是 JSON 对象就抛错。
    private static func cursorConfig() throws -> [String: Any] {
        guard let data = try? Data(contentsOf: cursorConfigFile), !data.isEmpty else {
            if FileManager.default.fileExists(atPath: cursorConfigFile.path),
               (try? Data(contentsOf: cursorConfigFile)) == nil { throw UnreadableConfig(path: cursorConfigFile.path) }
            return [:]
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UnreadableConfig(path: cursorConfigFile.path)
        }
        return root
    }

    private static var cursorConfigFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cursor/mcp.json")
    }

    private static func writeCursor(_ root: [String: Any]) throws {
        try write(JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
                  to: cursorConfigFile)
    }

    private static func write(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            let backup = url.appendingPathExtension("baobox.bak")
            try? fm.removeItem(at: backup)
            try? fm.copyItem(at: url, to: backup)
        }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
}
