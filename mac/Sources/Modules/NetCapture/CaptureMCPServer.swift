import Foundation

/// 网络抓包的本地 MCP 服务（`127.0.0.1:<mcpPort>`）：暴露查询抓包结果的工具供 AI 调用。
///
/// 监听与 HTTP / JSON-RPC 在 `Core/MCP/MCPHTTPServer`，这里只给工具表和端口。仅监听 loopback、无鉴权。
/// 数据读 `FlowSnapshotStore.shared.get()`（线程安全快照）。开关独立于抓包代理；关 = 停服务、释放端口。
/// 注册进 Claude Code / Codex 是独立的显式动作（写配置文件），不随开关自动改，避免污染用户配置。
@MainActor
final class CaptureMCPServer: MCPHTTPServer {
    static let shared = CaptureMCPServer()

    /// 注册进 AI 配置时用的服务器名。
    nonisolated static let serverName = "baobox-netcapture"

    private init() {
        super.init(name: Self.serverName, port: { NetCaptureEnv.mcpPort }, handler: CaptureMCPHandler())
    }

    /// 配置页「本地 MCP」的开关：开 / 关并记住（下次启动照这个来）。
    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: NetCaptureEnv.Keys.mcpEnabled)
        on ? start() : stop()
    }

    /// App 启动时：上次开着就接着开。
    func startIfEnabled() {
        if UserDefaults.standard.bool(forKey: NetCaptureEnv.Keys.mcpEnabled) { start() }
    }

    /// 写进各家配置文件的那一条（显式动作，后台线程调用）。
    nonisolated static var registration: MCPClientRegistration {
        MCPClientRegistration(name: serverName, url: "http://127.0.0.1:\(NetCaptureEnv.mcpPort)/mcp")
    }
}

/// 工具表与调用。在各连接自己的队列上跑，同步算完就回。
private struct CaptureMCPHandler: MCPToolHandler {
    var tools: [[String: Any]] { Self.toolSchemas }

    func call(name: String, arguments: [String: Any], client: String?, reply: @escaping (MCPToolResult) -> Void) {
        reply(.text(MCPTools.call(name: name, arguments: arguments)))
    }

    // MARK: 工具 schema

    static let toolSchemas: [[String: Any]] = baseToolSchemas + MCPControlTools.schemas

    private static let baseToolSchemas: [[String: Any]] = [
        [
            "name": "list_flows",
            "description": "List recent captured HTTP / WebSocket flows (the HTTP / WebSocket tab; summaries). Optional filters: limit, host, method, status, device. device = device key from list_devices (wg:<id> for a WireGuard device, otherwise the client IP). Each summary ends with @<device key> and its start time (ISO 8601), and requests sent by replay_flow (or Replay in the window) with [replay of <original id>]. Rows that were not decrypted carry [passthrough: <reason>] (handshake_failed, out_of_scope, decrypt_off); get_flow explains the reason.",
            "inputSchema": ["type": "object", "properties": [
                "limit": ["type": "integer"],
                "host": ["type": "string"],
                "method": ["type": "string"],
                "status": ["type": "integer"],
                "device": ["type": "string"],
            ]],
        ],
        [
            "name": "get_flow",
            "description": "Get one flow's full detail (headers + body text) by id, including its source device.",
            "inputSchema": ["type": "object",
                            "properties": ["id": ["type": "string"]],
                            "required": ["id"]],
        ],
        [
            "name": "search_flows",
            "description": "Search flows whose URL or body contains the query. Optional device = device key (from list_devices) to restrict to one device.",
            "inputSchema": ["type": "object",
                            "properties": ["query": ["type": "string"], "limit": ["type": "integer"],
                                           "device": ["type": "string"]],
                            "required": ["query"]],
        ],
        [
            "name": "list_devices",
            "description": "List capturing source devices with flow count and last activity. Each line: device key · type (This Mac / LAN / WireGuard) · name if it has one · flows · last activity. The key is wg:<id> for a WireGuard device (one per phone, named on the Config tab), otherwise the client IP. Use the key as the `device` argument to list_flows / search_flows / list_tcp_connections.",
            "inputSchema": ["type": "object", "properties": [:]],
        ],
        [
            "name": "latest_flows",
            "description": "Get the most recent N flow summaries.",
            "inputSchema": ["type": "object", "properties": ["n": ["type": "integer"]]],
        ],
        [
            "name": "clear_flows",
            "description": "Clear all captured flows. Returns how many were cleared.",
            "inputSchema": ["type": "object", "properties": [:]],
        ],
        [
            "name": "start_capture",
            "description": "Turn on This Mac (the system proxy points at Baobox). If this Mac does not trust Baobox's certificate yet, only the engine is started (no trust prompt). Other sources: set_config.",
            "inputSchema": ["type": "object", "properties": [:]],
        ],
        [
            "name": "stop_capture",
            "description": "Stop All: turn off every master switch on the Config tab; the engine stops and the system proxy is restored.",
            "inputSchema": ["type": "object", "properties": [:]],
        ],
        [
            "name": "capture_status",
            "description": "Report whether capture is running (and paused), its proxy address, and the number of HTTP flows and TCP connections. All switches: get_config.",
            "inputSchema": ["type": "object", "properties": [:]],
        ],
    ]
}

// MARK: - MCP 工具实现（读 FlowStore 快照，输出脱敏文本）

enum MCPTools {

    /// 分发工具调用，返回文本结果（供 MCP content）。在 MCP 连接队列调用（读线程安全快照）。
    static func call(name: String, arguments: [String: Any]) -> String {
        let flows = FlowSnapshotStore.shared.get()
        switch name {
        case "list_flows":
            var filtered = flows
            if let host = arguments["host"] as? String, !host.isEmpty {
                filtered = filtered.filter { $0.host.lowercased().contains(host.lowercased()) }
            }
            if let method = arguments["method"] as? String, !method.isEmpty {
                filtered = filtered.filter { $0.method.uppercased() == method.uppercased() }
            }
            if let status = arguments["status"] as? Int {
                filtered = filtered.filter { $0.statusCode == status || $0.statusClass == status }
            }
            if let device = arguments["device"] as? String, !device.isEmpty {
                filtered = filtered.filter { $0.deviceKey == device }
            }
            let limit = arguments["limit"] as? Int ?? 50
            return summaries(Array(filtered.suffix(limit)))
        case "latest_flows":
            let n = arguments["n"] as? Int ?? 20
            return summaries(Array(flows.suffix(n)))
        case "search_flows":
            let query = (arguments["query"] as? String ?? "").lowercased()
            let limit = arguments["limit"] as? Int ?? 50
            let device = arguments["device"] as? String
            let matched = flows.filter { flow in
                if let device, !device.isEmpty, flow.deviceKey != device { return false }
                if flow.url.lowercased().contains(query) { return true }
                if let b = flow.responseBody, let t = String(data: b, encoding: .utf8),
                   t.lowercased().contains(query) { return true }
                return false
            }
            return summaries(Array(matched.suffix(limit)))
        case "get_flow":
            guard let idStr = arguments["id"] as? String,
                  let flow = flows.first(where: { $0.id.uuidString == idStr }) else {
                return "flow not found"
            }
            return detail(flow)
        case "clear_flows":
            let count = flows.count
            DispatchQueue.main.async { MainActor.assumeIsolated { FlowStore.shared.clear() } }
            return "cleared \(count) flows"
        case "list_devices":
            return devices(flows)

        // MARK: 抓包控制（§16.1）—— 与 UI 互相驱动
        //
        // `NetCaptureEngine.shared` 是唯一事实源（@MainActor、@Published var state），UI 菜单/窗口都观察它。
        // 本处**不自持任何抓包状态**，只转发对该单例的调用/读取，故：
        //   MCP → UI：写操作 hop 到主线程改单例，UI 因观察同一 state 立即反映；
        //   UI → MCP：capture_status 每次实时读单例 state，UI 手动开关结果对 AI 立即可见。
        case "start_capture":
            let port = NetCaptureEnv.port
            // 写：hop 主线程走开关协调（MCP → UI 即时同步）。不带交互：证书已受信才打开「本机」，
            // 没受信就只起引擎，不替用户弹验证框。
            DispatchQueue.main.async { MainActor.assumeIsolated { NetCaptureSession.shared.startFromAutomation() } }
            return "starting This Mac on port \(port) (only the engine if the certificate is not trusted yet; see get_config)"
        case "stop_capture":
            DispatchQueue.main.async { MainActor.assumeIsolated { NetCaptureSession.shared.stopAll() } }
            return "stopped"
        case "capture_status":
            // 读：实时取单例 state。用 main.sync 从 MCP 连接队列取一次快照——
            // 主线程从不反向同步等待该连接队列（只向它 async 派发），故 main.sync 不会死锁。
            let snapshot: (label: String, address: String) = DispatchQueue.main.sync {
                MainActor.assumeIsolated { () -> (label: String, address: String) in
                    let engine = NetCaptureEngine.shared
                    let host = engine.listeners?.lan == true ? NetworkInterfaces.primaryIP() : "127.0.0.1"
                    switch engine.state {
                    case .running(let p):
                        // 只开着「给其他设备装证书」：引擎在跑但没有抓包来源。
                        guard NetCaptureSession.shared.capturing else {
                            return ("not capturing (certificate page on)", "\(host):\(p)")
                        }
                        return (NetCaptureSession.shared.paused ? "running (paused)" : "running", "\(host):\(p)")
                    case .starting: return ("starting", "")
                    case .failed: return ("failed", "")
                    case .stopped: return ("stopped", "")
                    }
                }
            }
            let tcpCount = TCPSnapshotStore.shared.get().count
            let address = snapshot.address.isEmpty ? "" : " \(snapshot.address)"
            return "\(snapshot.label)\(address) · \(flows.count) HTTP flows · \(tcpCount) TCP connections"
        default:
            return MCPControlTools.call(name: name, arguments: arguments) ?? "unknown tool: \(name)"
        }
    }

    private static func summaries(_ flows: [Flow]) -> String {
        if flows.isEmpty { return "(no flows)" }
        let iso = ISO8601DateFormatter()
        return flows.map { flow in
            let status = flow.statusCode.map(String.init) ?? "-"
            let dur = flow.durationMs.map { "\($0)ms" } ?? "-"
            let dec = MCPPassthrough.mark(decrypted: flow.decrypted, reason: flow.undecryptedReason?.rawValue)
            let dev = flow.deviceKey
            return "\(flow.id.uuidString) \(flow.method) \(status) \(flow.url) · \(dur) · \(flow.responseBytes)B\(dec) @\(dev)"
                + " \(iso.string(from: flow.startedAt))" + replayMark(flow)
        }.joined(separator: "\n")
    }

    /// 按设备键聚合设备列表（读快照 + 设备表的名字 / 别名），供 `list_devices`。
    private static func devices(_ flows: [Flow]) -> String {
        var buckets: [String: (count: Int, last: Date)] = [:]
        for flow in flows {
            let ip = flow.deviceKey
            var bucket = buckets[ip] ?? (0, Date.distantPast)
            bucket.count += 1
            if flow.startedAt > bucket.last { bucket.last = flow.startedAt }
            buckets[ip] = bucket
        }
        if buckets.isEmpty { return "(no devices)" }
        let iso = ISO8601DateFormatter()
        let sorted = buckets.sorted { $0.value.last > $1.value.last }
        return sorted.map { key, bucket in
            let (kind, name) = deviceKind(key)
            return MCPDeviceLine.format(key: key, kind: kind, name: name, count: bucket.count, last: iso.string(from: bucket.last))
        }.joined(separator: "\n")
    }

    /// 设备的类型和名字（没起名字是 nil，不重复 IP）。
    private static func deviceKind(_ key: String) -> (MCPDeviceLine.Kind, String?) {
        if key == NetCaptureEnv.unknownDeviceKey { return (.unknown, nil) }
        if let id = WireGuardDeviceTable.deviceID(fromKey: key) {
            return (.wireguard, WireGuardNameSnapshot.shared.name(id: id) ?? "(deleted)")
        }
        let alias = NetCaptureEnv.deviceAlias(for: key)
        return (key == "127.0.0.1" || key == "::1" ? .thisMac : .lan, alias)
    }

    /// MCP 侧设备名（英文，AI 面向）：WireGuard 设备 → 设备表里的名字（删了是 (deleted WireGuard device)）；
    /// 其余：别名 → This Mac（回环）→ IP。
    static func deviceLabel(_ key: String) -> String {
        if key == NetCaptureEnv.unknownDeviceKey { return "(unknown)" }
        if let id = WireGuardDeviceTable.deviceID(fromKey: key) {
            return WireGuardNameSnapshot.shared.name(id: id).map { "WireGuard: \($0)" } ?? "(deleted WireGuard device)"
        }
        if let alias = NetCaptureEnv.deviceAlias(for: key) { return alias }
        if key == "127.0.0.1" || key == "::1" { return "This Mac" }
        return key
    }

    /// 重发出来的那一行：` [replay of <原 id>]`，不知道原 id 就 ` [replay]`（界面上标「重发」用的同一个字段）。
    private static func replayMark(_ flow: Flow) -> String {
        guard flow.isReplay else { return "" }
        return flow.replayOf.map { " [replay of \($0.uuidString)]" } ?? " [replay]"
    }

    private static func detail(_ flow: Flow) -> String {
        var lines: [String] = ["\(flow.method) \(flow.url)"]
        if flow.isReplay { lines.append("Replay of: " + (flow.replayOf?.uuidString ?? "(unknown flow)")) }
        lines.append("Status: \(flow.statusCode.map(String.init) ?? "-") · \(flow.durationMs.map { "\($0)ms" } ?? "-")")
        lines.append("Device: \(flow.deviceKey) (\(deviceLabel(flow.deviceKey)))")
        lines.append("Started: \(ISO8601DateFormatter().string(from: flow.startedAt))")
        if let why = MCPPassthrough.detailLine(decrypted: flow.decrypted, reason: flow.undecryptedReason?.rawValue) {
            lines.append(why)
        }
        lines.append("-- Request headers --")
        for h in flow.requestHeaders { lines.append("\(h.name): \(MCPRedaction.value(name: h.name, value: h.value))") }
        if let body = flow.requestBody, let text = String(data: body, encoding: .utf8) {
            lines.append("-- Request body --"); lines.append(String(text.prefix(8000)))
        }
        lines.append("-- Response headers --")
        for h in flow.responseHeaders { lines.append("\(h.name): \(MCPRedaction.value(name: h.name, value: h.value))") }
        if let body = flow.responseBody {
            // 正文已由引擎解压。
            if let text = String(data: body, encoding: .utf8) {
                lines.append("-- Response body --"); lines.append(String(text.prefix(16000)))
            } else {
                lines.append("-- Response body -- (binary, \(body.count) bytes)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
