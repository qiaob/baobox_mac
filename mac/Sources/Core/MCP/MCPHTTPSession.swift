import Foundation
import Network

// MARK: - 单次 HTTP/JSON-RPC 会话

/// 读一个 HTTP 请求（headers + Content-Length body），处理 MCP JSON-RPC，回一个 JSON 响应后关闭。
/// 在自身连接队列上运行；工具可以晚些再回（`MCPToolHandler.call` 的 reply），回之前连接一直开着。
///
/// 没有别的对象持有它：它活多久靠接收回调强引用自己撑着（每个回调只调一次、调完就放掉），回完响应、连接关掉就释放。
/// 原来回调里是 `[weak self]`，`start()` 一返回会话就被释放，回调里的 self 永远是 nil —— 服务只建连接、从不应答。
final class MCPHTTPSession: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    /// 服务听的端口：`Host` 头只认 `127.0.0.1:<它>` / `localhost:<它>`。
    private let port: UInt16
    private let name: String
    private let handler: MCPToolHandler
    private var buffer = Data()

    init(connection: NWConnection, queue: DispatchQueue, port: UInt16, name: String, handler: MCPToolHandler) {
        self.connection = connection
        self.queue = queue
        self.port = port
        self.name = name
        self.handler = handler
    }

    func start() {
        connection.start(queue: queue)
        readMore()
    }

    private func readMore() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
            if let data { self.buffer.append(data) }
            if error != nil { self.connection.cancel(); return }
            if let (method, headers, body) = self.tryParseRequest() {
                self.handle(method: method, headers: headers, body: body)
            } else if isComplete {
                self.connection.cancel()
            } else {
                self.readMore()
            }
        }
    }

    /// 尝试解析完整 HTTP 请求（请求行、headers 到 \r\n\r\n，body 满足 Content-Length）。不完整返回 nil。
    private func tryParseRequest() -> (method: String, headers: [String: String], body: Data)? {
        guard let range = buffer.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A])) else { return nil }
        let headerText = String(data: buffer.subdata(in: buffer.startIndex..<range.lowerBound),
                                encoding: .isoLatin1) ?? ""
        let lines = headerText.components(separatedBy: "\r\n")
        let method = lines.first?.split(separator: " ").first.map(String.init) ?? ""
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[line.startIndex..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = range.upperBound
        let available = buffer.distance(from: bodyStart, to: buffer.endIndex)
        guard available >= length else { return nil }
        let end = buffer.index(bodyStart, offsetBy: length)
        return (method, headers, buffer.subdata(in: bodyStart..<end))
    }

    private func handle(method httpMethod: String, headers: [String: String], body: Data) {
        // 网页发来的（带 Origin、Host 不对、不是 JSON 的 POST、预检）一律拒绝。
        if let rejection = MCPRequestGate.check(method: httpMethod, headers: headers, port: port) {
            respond(status: rejection.status, json: ["error": rejection.reason])
            return
        }
        guard case .allowed(let client) = handler.authorize(bearer: MCPProtocol.bearer(headers["authorization"])) else {
            respond(status: "401 Unauthorized", json: ["error": "missing or unknown bearer token"])
            return
        }
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            respond(status: "400 Bad Request", json: ["error": "invalid JSON"])
            return
        }
        let method = json["method"] as? String ?? ""
        let id = json["id"]
        let params = json["params"] as? [String: Any] ?? [:]

        // JSON-RPC 通知（无 id，如 notifications/initialized）→ 202 无体。
        if id == nil {
            respond(status: "202 Accepted", json: nil)
            return
        }

        switch method {
        case "initialize":
            respondRPC(id: id, result: MCPProtocol.initializeResult(requested: params["protocolVersion"] as? String,
                                                                    name: name, instructions: handler.instructions))
        case "tools/list":
            respondRPC(id: id, result: ["tools": handler.tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            handler.call(name: name, arguments: args, client: client) { [self] result in
                queue.async { self.respondRPC(id: id, result: result.payload) }
            }
        default:
            respondRPC(id: id, error: ["code": -32601, "message": "method not found"])
        }
    }

    // MARK: 响应

    private func respondRPC(id: Any?, result: [String: Any]) {
        var payload: [String: Any] = ["jsonrpc": "2.0", "result": result]
        payload["id"] = id ?? NSNull()
        respond(status: "200 OK", json: payload)
    }

    private func respondRPC(id: Any?, error: [String: Any]) {
        var payload: [String: Any] = ["jsonrpc": "2.0", "error": error]
        payload["id"] = id ?? NSNull()
        respond(status: "200 OK", json: payload)
    }

    private func respond(status: String, json: [String: Any]?) {
        let bodyData: Data
        if let json { bodyData = (try? JSONSerialization.data(withJSONObject: json)) ?? Data() }
        else { bodyData = Data() }
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: application/json\r\n"
        head += "Content-Length: \(bodyData.count)\r\n"
        head += "Connection: close\r\n\r\n"
        let response = Data(head.utf8) + bodyData
        connection.send(content: response, completion: .contentProcessed { [connection] _ in
            connection.cancel()
        })
    }
}
