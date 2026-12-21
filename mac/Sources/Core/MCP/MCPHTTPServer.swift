import Foundation
import Network

/// 本地 MCP 服务（Streamable HTTP，`127.0.0.1:<端口>`）的监听部分，网络抓包和 AI 操作电脑各开一个。
///
/// 传输：极简 HTTP + JSON-RPC（`initialize` / `tools/list` / `tools/call`），仅监听 loopback；工具、令牌由 `MCPToolHandler` 给。
@MainActor
class MCPHTTPServer: ObservableObject {
    @Published private(set) var isRunning = false
    /// 上一次没起来（多半是端口被别的程序占了）。
    @Published private(set) var failedToStart = false
    /// 此刻在听的端口（设置里的端口改了要关掉再打开才生效）。
    private(set) var listeningPort: UInt16?

    private let name: String
    private let port: () -> UInt16
    private let handler: MCPToolHandler

    private var listener: NWListener?
    /// 取消了、还没关完的那一个（端口还占着）。
    private var stopping: NWListener?
    /// 关完它就起新的（刚关又开）。
    private var startWhenStopped = false
    private let queue: DispatchQueue

    init(name: String, port: @escaping () -> UInt16, handler: MCPToolHandler) {
        self.name = name
        self.port = port
        self.handler = handler
        self.queue = DispatchQueue(label: "com.baobox.mcp.\(name)")
    }

    var endpointURL: String { "http://127.0.0.1:\(port())/mcp" }

    // MARK: - 启停

    func start() {
        // 已经有监听器（在跑或正在起来）就不再起一个。
        guard listener == nil else { return }
        // 上一个还在关（取消是异步的，端口还占着）：等它关完再起，免得刚关又开时新的绑不上端口。
        if stopping != nil {
            startWhenStopped = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                // 兜底：迟迟收不到 cancelled 也照起。
                guard let self, self.startWhenStopped else { return }
                self.startWhenStopped = false
                self.stopping = nil
                self.start()
            }
            return
        }
        let port = self.port()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        // 仅绑 loopback（127.0.0.1），不对外暴露。
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { return }
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: endpointPort)
        guard let listener = try? NWListener(using: params) else { return }
        self.listener = listener
        listeningPort = port

        listener.stateUpdateHandler = { [weak self, weak listener] state in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let listener else { return }
                    self.handleListener(listener, state: state)
                }
            }
        }
        let name = self.name
        let handler = self.handler
        listener.newConnectionHandler = { connection in
            MCPHTTPSession(connection: connection, queue: DispatchQueue(label: "com.baobox.mcp.\(name).conn"),
                           port: port, name: name, handler: handler).start()
        }
        listener.start(queue: queue)
    }

    /// 监听器的状态变化。只认现在这一个：停掉又打开时，旧监听器晚到的 cancelled / failed 不能把新的状态改掉。
    private func handleListener(_ changed: NWListener, state: NWListener.State) {
        if changed === stopping {
            if case .cancelled = state {
                stopping = nil
                if startWhenStopped {
                    startWhenStopped = false
                    start()
                }
            }
            return
        }
        guard changed === listener else { return }
        switch state {
        case .ready:
            isRunning = true
            failedToStart = false
        case .failed:
            // 起不来（端口被占）：这次开关显示关；记住的开关不改，下次启动再试。只有用户自己关掉才记成关。
            listener = nil
            listeningPort = nil
            isRunning = false
            failedToStart = true
            stopping = changed
            changed.cancel()
        case .cancelled:
            isRunning = false
        default:
            break
        }
    }

    func stop() {
        failedToStart = false
        startWhenStopped = false
        if let listener {
            stopping = listener
            listener.cancel()
        }
        listener = nil
        listeningPort = nil
        isRunning = false
    }
}
