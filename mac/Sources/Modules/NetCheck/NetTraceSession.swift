import Foundation

/// 一次路由追踪怎么结束的。
enum NetTraceEnding: Equatable {
    /// 到达目标
    case reached
    /// 最多跳数内没到达
    case notReached
    /// 末尾连续几跳都没回，提前停了
    case silent
    /// 用户停的
    case stopped
    case failed(String)
}

/// 路由页的状态：起停系统 traceroute、逐行解析、后台查主机名与归属。只在用户点了才跑，结果只在内存里。
/// 见 docs/netcheck/TRACEROUTE.md。
@MainActor
final class NetTraceSession: ObservableObject {
    static let shared = NetTraceSession()

    static let protocolKey = "netcheck.trace.protocol"
    static let lookupOwnerKey = "netcheck.trace.lookupOwner"
    /// 同时最多几个归属请求
    private static let ownerConcurrency = 3

    @Published var targetInput = ""
    @Published var inputError: String?
    @Published private(set) var running = false
    /// 输入里的主机（域名或 IP）
    @Published private(set) var host: String?
    /// 实际追踪的地址；还在解析域名时是 nil
    @Published private(set) var targetIP: String?
    @Published private(set) var hops: [NetTraceHop] = []
    @Published private(set) var ending: NetTraceEnding?
    @Published private(set) var startedAt: Date?
    /// 去目标的流量走的隧道网卡（`utun5`）；不走隧道是 nil（TRACEROUTE.md §6）
    @Published private(set) var tunnelInterface: String?
    /// 没到达时 traceroute 在 stderr 报的发包错误（`sendto: Host is down`），给状态行下面一行说明
    @Published private(set) var sendError: String?
    @Published private(set) var finishedAt: Date?
    /// 地址 → 反查到的主机名
    @Published private(set) var names: [String: String] = [:]
    /// 地址 → 归属
    @Published private(set) var owners: [String: NetCheckIPInfo] = [:]

    @Published var proto: NetTraceProtocol {
        didSet { UserDefaults.standard.set(proto.rawValue, forKey: Self.protocolKey) }
    }

    /// 查每一跳的归属（发给 ipapi.is），默认开（TRACEROUTE.md §5）。
    @Published var lookupOwner: Bool {
        didSet {
            UserDefaults.standard.set(lookupOwner, forKey: Self.lookupOwnerKey)
            guard lookupOwner != oldValue else { return }
            if lookupOwner {
                hops.flatMap(\.addresses).forEach(enqueueOwner)
            } else {
                // 排着还没发的不发了；之后再打开时还能补查
                requestedOwners.subtract(ownerQueue)
                ownerQueue = []
            }
        }
    }

    private var generation = 0
    private var process: Process?
    private var parser = NetTraceParser()
    /// 停的原因在进程退出前就定了（用户点停止 / 连续无回应）
    private var stopReason: NetTraceEnding?
    private var requestedNames = Set<String>()
    private var requestedOwners = Set<String>()
    private var ownerQueue: [String] = []
    private var activeOwnerLookups = 0
    private var ownerEngine: NetCheckEngine?

    private init() {
        let defaults = UserDefaults.standard
        proto = NetTraceProtocol(rawValue: defaults.string(forKey: Self.protocolKey) ?? "") ?? .icmp
        lookupOwner = defaults.object(forKey: Self.lookupOwnerKey) as? Bool ?? true
    }

    // MARK: - 起停

    /// 追踪输入框里的目标。传入 `raw` 时先填进输入框。正在追踪别的就先停掉那一次。
    func start(raw: String? = nil) {
        if let raw { targetInput = raw }
        let trimmed = targetInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = NetTraceLogic.target(trimmed) else {
            inputError = L("netcheck.trace.error.invalidTarget")
            return
        }
        inputError = nil
        abandonCurrent()
        let current = generation

        host = target.host
        targetIP = nil
        hops = []
        names = [:]
        owners = [:]
        ending = nil
        sendError = nil
        tunnelInterface = nil
        startedAt = Date()
        finishedAt = nil
        running = true
        parser = NetTraceParser()
        stopReason = nil
        requestedNames = []
        requestedOwners = []
        ownerQueue = []
        activeOwnerLookups = 0
        ownerEngine = nil

        let hostName = target.host
        let isLiteral = target.isLiteral
        DispatchQueue.global(qos: .userInitiated).async {
            let resolved: Result<String, NetCheckFailure> = isLiteral ? .success(hostName) : NetTraceResolver.resolve(hostName)
            let interface = (try? resolved.get()).flatMap(NetTraceResolver.routeInterface)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let session = NetTraceSession.shared
                    guard session.generation == current else { return }
                    switch resolved {
                    case .success(let ip):
                        session.tunnelInterface = interface.flatMap { NetTraceLogic.isTunnelInterface($0) ? $0 : nil }
                        session.launch(ip: ip, generation: current)
                    case .failure(let why): session.finish(.failed(why.message))
                    }
                }
            }
        }
    }

    /// 停止当前追踪：已经出来的跳留着。
    func stop() {
        guard running else { return }
        if let process {
            // 已经自己退出、收尾还没轮到：不改成「已停止」，让它按实际结果收尾
            if process.isRunning {
                // 已经因为连续无回应在停了：不改成「已停止」
                if stopReason == nil { stopReason = .stopped }
                process.terminate()
            }
        } else {
            // 还在解析域名：让解析的回调作废
            generation += 1
            finish(.stopped)
        }
    }

    /// 关窗口、退出 App：停追踪，排着还没发的归属请求也不发了（已经发出去的回来照样填上）。
    func stopAll() {
        stop()
        requestedOwners.subtract(ownerQueue)
        ownerQueue = []
    }

    /// 作废当前这一次（开始新的一次之前）：进程结束掉，它之后的回调都不算。
    private func abandonCurrent() {
        generation += 1
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    private func launch(ip: String, generation current: Int) {
        targetIP = ip
        let ipv6 = NetTraceLogic.isIPv6(ip)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: NetTracePlan.executable(ipv6: ipv6))
        process.arguments = NetTracePlan.arguments(target: ip, proto: proto)
        process.standardInput = FileHandle.nullDevice
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        // 进程退出、stdout 读到头、stderr 读到头三件事都到了才收尾：这样最后几行一定先于「结束」送到主线程。
        let reader = NetTraceOutputReader()
        let done = DispatchGroup()
        done.enter()
        done.enter()
        done.enter()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            let lines = data.isEmpty ? reader.finishStdout() : reader.stdout(data)
            if !lines.isEmpty {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { NetTraceSession.shared.receive(lines, generation: current) }
                }
            }
            if data.isEmpty, reader.markStdoutClosed() {
                handle.readabilityHandler = nil
                done.leave()
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                if reader.markStderrClosed() {
                    handle.readabilityHandler = nil
                    done.leave()
                }
            } else {
                reader.stderr(data)
            }
        }
        process.terminationHandler = { finished in
            reader.setStatus(finished.terminationStatus)
            done.leave()
        }

        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            finish(.failed(L("netcheck.trace.error.launch \(error.localizedDescription)")))
            return
        }
        self.process = process
        done.notify(queue: .main) {
            MainActor.assumeIsolated {
                NetTraceSession.shared.processExited(status: reader.status, errorTail: reader.errorTail(), generation: current)
            }
        }
    }

    // MARK: - 输出

    private func receive(_ lines: [String], generation current: Int) {
        guard generation == current else { return }
        var changed = false
        for line in lines where parser.consume(line) {
            changed = true
        }
        guard changed else { return }
        hops = parser.hops
        for address in hops.flatMap(\.addresses) {
            requestName(address, generation: current)
            enqueueOwner(address)
        }
        if stopReason == nil, NetTraceLogic.shouldStopForSilence(hops) {
            stopReason = .silent
            if let process, process.isRunning { process.terminate() }
        }
    }

    private func processExited(status: Int32, errorTail: String?, generation current: Int) {
        guard generation == current else { return }
        process = nil
        // 先看到没到：停的那一刻最后半行才冲出来、里面正好是目标时，按「已到达」收尾
        if let ip = targetIP, NetTraceLogic.reached(hops, target: ip) {
            finish(.reached)
        } else if let reason = stopReason {
            sendError = errorTail
            finish(reason)
        } else if hops.isEmpty {
            finish(.failed(errorTail ?? L("netcheck.trace.error.noOutput \(Int(status))")))
        } else {
            sendError = errorTail
            finish(.notReached)
        }
    }

    private func finish(_ result: NetTraceEnding) {
        ending = result
        running = false
        finishedAt = Date()
    }

    // MARK: - 主机名、归属

    private func requestName(_ address: String, generation current: Int) {
        guard requestedNames.insert(address).inserted else { return }
        NetTraceResolver.reverse(address) { name in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let session = NetTraceSession.shared
                    guard session.generation == current, let name else { return }
                    session.names[address] = name
                }
            }
        }
    }

    private func enqueueOwner(_ address: String) {
        guard lookupOwner, !NetTraceLogic.isLocal(address), requestedOwners.insert(address).inserted else { return }
        ownerQueue.append(address)
        pumpOwners()
    }

    private func pumpOwners() {
        while lookupOwner, activeOwnerLookups < Self.ownerConcurrency, !ownerQueue.isEmpty {
            let address = ownerQueue.removeFirst()
            let engine = ownerEngine ?? NetCheckEngine(apiKey: NetCheckKeychain.load() ?? "", dnsProbes: 1)
            ownerEngine = engine
            activeOwnerLookups += 1
            let current = generation
            Task { @MainActor in
                let result = await engine.lookup(address)
                guard self.generation == current else { return }
                self.activeOwnerLookups -= 1
                if case .success(let info) = result { self.owners[address] = info }
                self.pumpOwners()
            }
        }
    }

    // MARK: - 给界面

    /// 每个地址后面的说明：主机名、「内网」或归属。
    func detail(for address: String) -> String {
        var parts: [String] = []
        if let name = names[address] { parts.append(name) }
        if NetTraceLogic.isLocal(address) {
            parts.append(L("netcheck.trace.local"))
        } else if let owner = owners[address] {
            if NetTraceLogic.isDoDRegistered(address, asn: owner.asn) {
                parts.append(L("netcheck.trace.dodOwner"))
            } else {
                parts.append(NetCheckText.traceOwner(owner))
            }
        }
        return parts.joined(separator: " · ")
    }

    /// 走在 TUN 模式的 VPN / 代理里（TRACEROUTE.md §6）。
    /// 隧道提示，没有就 nil：Tailscale 出口节点 > 隧道网卡 > Fake-IP（TRACEROUTE.md §6）。
    var tunnelNote: String? {
        guard let targetIP else { return nil }
        if let node = NetTraceLogic.tailscaleExitNode(hops, names: names) {
            return L("netcheck.trace.tunnel.tailscale \(node)")
        }
        if let tunnelInterface {
            return L("netcheck.trace.tunnel.interface \(tunnelInterface)")
        }
        return NetTraceLogic.behindTunnel(target: targetIP, hops: hops) ? L("netcheck.trace.tunnelNote") : nil
    }

    /// 复制用的整段文本。
    func reportText() -> String {
        var lines: [String] = []
        if let host {
            lines.append(NetCheckText.traceHeadline(host: host, ip: targetIP))
        }
        if let ending {
            lines.append(NetCheckText.traceEnding(ending, hops: hops.last?.index ?? 0))
        }
        if let tunnelNote { lines.append(tunnelNote) }
        lines.append("")
        lines.append(contentsOf: NetTraceLogic.reportLines(hops) { self.detail(for: $0) })
        return lines.joined(separator: "\n")
    }
}

// MARK: - 子进程输出（后台线程写、主线程读，加锁）

private final class NetTraceOutputReader: @unchecked Sendable {
    private let lock = NSLock()
    private var outBuffer = NetTraceLineBuffer()
    private var errBuffer = NetTraceLineBuffer()
    private var errLines: [String] = []
    private var stdoutClosed = false
    private var stderrClosed = false
    private var exitStatus: Int32 = 0

    func stdout(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return outBuffer.append(data)
    }

    func finishStdout() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return outBuffer.flush()
    }

    func stderr(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        errLines.append(contentsOf: errBuffer.append(data))
        if errLines.count > 20 { errLines.removeFirst(errLines.count - 20) }
    }

    /// 第一次调用返回 true（EOF 可能被报好几次，只收一次尾）。
    func markStdoutClosed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !stdoutClosed else { return false }
        stdoutClosed = true
        return true
    }

    func markStderrClosed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !stderrClosed else { return false }
        stderrClosed = true
        errLines.append(contentsOf: errBuffer.flush())
        return true
    }

    func setStatus(_ status: Int32) {
        lock.lock()
        exitStatus = status
        lock.unlock()
    }

    var status: Int32 {
        lock.lock()
        defer { lock.unlock() }
        return exitStatus
    }

    /// stderr 里最后一行不是表头的话（`traceroute: unknown host x`、`connect: No route to host`）。
    func errorTail() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return errLines.last { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty && !trimmed.hasPrefix("traceroute to ") && !trimmed.hasPrefix("traceroute6 to ")
        }?.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - 解析域名、反查

enum NetTraceResolver {
    /// 反查用的队列：最多 6 个同时等系统解析器，不往全局队列上堆线程。
    private static let reverseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.baobox.netcheck.trace.reverse"
        queue.maxConcurrentOperationCount = 6
        queue.qualityOfService = .utility
        return queue
    }()

    /// 系统解析器解析域名（会阻塞：后台调用），有 IPv4 用 IPv4。
    static func resolve(_ host: String) -> Result<String, NetCheckFailure> {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &result)
        guard status == 0, let first = result else {
            let reason = String(cString: gai_strerror(status))
            return .failure(NetCheckFailure(L("netcheck.trace.error.resolve \(host) \(reason)")))
        }
        defer { freeaddrinfo(first) }
        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            cursor = entry.pointee.ai_next
            guard let addr = entry.pointee.ai_addr else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, entry.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.append(String(cString: buffer))
            }
        }
        guard let picked = NetTraceLogic.pickAddress(addresses.map(NetTraceLogic.stripScope)) else {
            return .failure(NetCheckFailure(L("netcheck.trace.error.noAddress \(host)")))
        }
        return .success(picked)
    }

    /// 去这个地址的流量从哪块网卡出去（`route -n get`，只读本机路由表）。会阻塞：后台调用。
    static func routeInterface(_ address: String) -> String? {
        let arguments = NetTraceLogic.isIPv6(address) ? ["-n", "get", "-inet6", address] : ["-n", "get", address]
        return Shell.output("/sbin/route", arguments).flatMap(NetTraceLogic.routeInterface)
    }

    /// 反查主机名，查不到给 nil。回调在后台线程。
    static func reverse(_ address: String, completion: @escaping @Sendable (String?) -> Void) {
        reverseQueue.addOperation {
            completion(lookUpName(address))
        }
    }

    private static func lookUpName(_ address: String) -> String? {
        var storage = sockaddr_storage()
        var length: socklen_t
        if let bytes = NetCheckLogic.ipv4Bytes(address) {
            var sin = sockaddr_in()
            sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sin.sin_family = sa_family_t(AF_INET)
            withUnsafeMutableBytes(of: &sin.sin_addr) { $0.copyBytes(from: bytes) }
            length = socklen_t(MemoryLayout<sockaddr_in>.size)
            withUnsafeMutableBytes(of: &storage) { raw in
                withUnsafeBytes(of: &sin) { raw.copyMemory(from: $0) }
            }
        } else if let bytes = NetCheckLogic.ipv6Bytes(address) {
            var sin6 = sockaddr_in6()
            sin6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            sin6.sin6_family = sa_family_t(AF_INET6)
            withUnsafeMutableBytes(of: &sin6.sin6_addr) { $0.copyBytes(from: bytes) }
            length = socklen_t(MemoryLayout<sockaddr_in6>.size)
            withUnsafeMutableBytes(of: &storage) { raw in
                withUnsafeBytes(of: &sin6) { raw.copyMemory(from: $0) }
            }
        } else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withUnsafePointer(to: &storage) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, length, &buffer, socklen_t(buffer.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard status == 0 else { return nil }
        let name = String(cString: buffer)
        guard !name.isEmpty, !NetCheckLogic.sameAddress(name, address) else { return nil }
        return name
    }
}
