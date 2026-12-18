import Foundation

// 路由追踪的纯逻辑：traceroute 的参数、逐行解析成跳、到达 / 连续无回应 / TUN 的判断、复制文本。
// 只依赖 Foundation，进 BaoboxTests。见 docs/netcheck/TRACEROUTE.md。

// MARK: - 参数

/// 探测方式。ICMP 同 Windows tracert（路由器回得更多），UDP 是 traceroute 的默认。
enum NetTraceProtocol: String, CaseIterable, Equatable {
    case icmp, udp
}

/// traceroute 的固定参数（TRACEROUTE.md §2）。
enum NetTracePlan {
    static let maxHops = 30
    static let probesPerHop = 3
    /// 每次探测最多等几秒
    static let waitSeconds = 2
    /// 末尾连续这么多跳全超时就停（TRACEROUTE.md §3）
    static let silentStopHops = 6

    static let ipv4Executable = "/usr/sbin/traceroute"
    static let ipv6Executable = "/usr/sbin/traceroute6"

    static func executable(ipv6: Bool) -> String {
        ipv6 ? ipv6Executable : ipv4Executable
    }

    /// `-n`：不让 traceroute 逐个同步反查（会把一跳卡住几秒），主机名由我们在后台并发查。
    static func arguments(target: String, proto: NetTraceProtocol) -> [String] {
        var arguments = ["-n", "-q", "\(probesPerHop)", "-w", "\(waitSeconds)", "-m", "\(maxHops)"]
        if proto == .icmp { arguments.append("-I") }
        arguments.append(target)
        return arguments
    }
}

// MARK: - 一跳

/// 一次探测：回了就有地址和延迟，超时两者都没有。
struct NetTraceProbe: Equatable {
    var address: String?
    /// 秒
    var rtt: TimeInterval?
    /// `!H`（主机不可达）、`!N`（网络不可达）、`!X`（被管理禁止）这类标记，原样保留
    var flags: [String] = []

    static let timeout = NetTraceProbe(address: nil, rtt: nil)
}

struct NetTraceHop: Equatable {
    let index: Int
    var probes: [NetTraceProbe] = []

    /// 回复过的地址，按出现顺序去重（负载均衡时一跳有几个）
    var addresses: [String] {
        var seen = Set<String>()
        return probes.compactMap(\.address).filter { seen.insert($0).inserted }
    }

    var replies: [TimeInterval] { probes.compactMap(\.rtt) }

    var average: TimeInterval? {
        let values = replies
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    var best: TimeInterval? { replies.min() }
    var worst: TimeInterval? { replies.max() }
    var lossCount: Int { probes.filter { $0.rtt == nil }.count }

    /// 这一跳探测都做完了，而且一次都没回
    var silent: Bool {
        probes.count >= NetTracePlan.probesPerHop && probes.allSatisfy { $0.rtt == nil }
    }
}

// MARK: - 按行切

/// 子进程的输出一块一块到：攒起来按 `\n` 切出完整的行，最后半行等结束时 `flush`。
struct NetTraceLineBuffer {
    private var pending = Data()

    mutating func append(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            let lineData = pending[pending.startIndex..<newline]
            lines.append(Self.decode(lineData))
            pending = Data(pending[pending.index(after: newline)...])
        }
        return lines
    }

    mutating func flush() -> [String] {
        guard !pending.isEmpty else { return [] }
        let line = Self.decode(pending)
        pending = Data()
        return [line]
    }

    private static func decode(_ data: Data) -> String {
        var text = String(decoding: data, as: UTF8.self)
        if text.hasSuffix("\r") { text.removeLast() }
        return text
    }
}

// MARK: - 解析

/// 把 `traceroute -n` / `traceroute6 -n` 的标准输出逐行解析成跳（TRACEROUTE.md §3）：
///
/// ```
///  1  * * *
///  5  165.21.193.22  8.881 ms *  8.654 ms
/// 13  172.69.117.39  7.783 ms
///     172.69.117.60  8.086 ms  7.430 ms
/// ```
///
/// 行首是整数 = 新的一跳；行首是地址或 `*`（缩进的续行）= 同一跳换了地址 / 被错误文字挤到下一行的探测。
/// 发包失败时 traceroute 会把 `traceroute: wrote <ip> 48 chars, ret=-1` 直接写进 stdout、夹在这一跳中间，先去掉。
/// 表头、错误行不是跳，跳过。
struct NetTraceParser {
    private(set) var hops: [NetTraceHop] = []
    /// 这一跳里此后的回复来自哪个地址
    private var currentAddress: String?

    /// 吃一行。跳有变化返回 true。
    @discardableResult
    mutating func consume(_ rawLine: String) -> Bool {
        let line = NetTraceLogic.removeSendErrors(rawLine)
        let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let first = tokens.first else { return false }
        let rest: ArraySlice<String>
        if let index = Int(first), index > 0 {
            hops.append(NetTraceHop(index: index))
            currentAddress = nil
            rest = tokens.dropFirst()
        } else if !hops.isEmpty, first == "*" || NetTraceLogic.isAddress(first) {
            // 续行：同一跳换了地址，或者发包失败的错误文字把这一跳的后几次探测挤到了下一行
            rest = tokens[...]
        } else {
            return false
        }
        guard var hop = hops.popLast() else { return false }
        var cursor = rest.startIndex
        while cursor < rest.endIndex {
            let token = rest[cursor]
            if token == "*" {
                hop.probes.append(.timeout)
            } else if NetTraceLogic.isAddress(token) {
                currentAddress = NetTraceLogic.stripScope(token)
            } else if token.hasPrefix("!") {
                if let last = hop.probes.indices.last, hop.probes[last].rtt != nil {
                    hop.probes[last].flags.append(token)
                }
            } else if let value = Double(token), value.isFinite, value >= 0,
                      rest.index(after: cursor) < rest.endIndex, rest[rest.index(after: cursor)] == "ms" {
                hop.probes.append(NetTraceProbe(address: currentAddress, rtt: value / 1000))
                cursor = rest.index(after: cursor)
            }
            cursor = rest.index(after: cursor)
        }
        hops.append(hop)
        return true
    }
}

// MARK: - 判断

enum NetTraceLogic {

    /// 输入框里要追踪的主机：裸 IP（含不带方括号的 IPv6，诊断页的解析不收它）直接用；
    /// 其余按诊断页的规则（域名、网址、`host:port`、`[IPv6]:port`）取 host。认不出 nil。
    static func target(_ raw: String) -> (host: String, isLiteral: Bool)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let unbracketed = trimmed.hasPrefix("[") && trimmed.hasSuffix("]") ? String(trimmed.dropFirst().dropLast()) : trimmed
        // 带作用域的链路本地地址（`fe80::1%en0`）保留作用域：traceroute6 要靠它选网卡
        if isAddress(unbracketed) { return (unbracketed, true) }
        guard let parsed = NetDiagLogic.parseTarget(trimmed) else { return nil }
        return (parsed.host, parsed.isIPLiteral)
    }

    /// IPv4 或 IPv6 地址（IPv6 可带 `%en0` 这种作用域）。
    static func isAddress(_ text: String) -> Bool {
        NetCheckLogic.ipv4Bytes(text) != nil || NetCheckLogic.ipv6Bytes(stripScope(text)) != nil
    }

    static func stripScope(_ text: String) -> String {
        guard let percent = text.firstIndex(of: "%") else { return text }
        return String(text[..<percent])
    }

    static func isIPv6(_ address: String) -> Bool {
        NetCheckLogic.ipv6Bytes(stripScope(address)) != nil
    }

    /// 解析出好几个地址时选哪个：有 IPv4 用 IPv4（很多网络有 AAAA 却没有 IPv6 路由），否则第一个 IPv6。
    static func pickAddress(_ candidates: [String]) -> String? {
        candidates.first { NetCheckLogic.ipv4Bytes($0) != nil } ?? candidates.first { isIPv6($0) }
    }

    /// 某一跳回复的地址里有目标。
    static func reached(_ hops: [NetTraceHop], target: String) -> Bool {
        let target = stripScope(target)
        return hops.contains { hop in hop.addresses.contains { NetCheckLogic.sameAddress($0, target) } }
    }

    /// 末尾连续几跳完全没回。
    static func silentTail(_ hops: [NetTraceHop]) -> Int {
        var count = 0
        for hop in hops.reversed() {
            guard hop.silent else { break }
            count += 1
        }
        return count
    }

    static func shouldStopForSilence(_ hops: [NetTraceHop]) -> Bool {
        silentTail(hops) >= NetTracePlan.silentStopHops
    }

    /// 去掉 traceroute 夹在 stdout 里的发包失败文字（`traceroute: wrote 10.0.0.9 48 chars, ret=-1`，traceroute6 同样格式）。
    static func removeSendErrors(_ line: String) -> String {
        guard line.contains(": wrote ") else { return line }
        return line.replacingOccurrences(of: #"traceroute6?: wrote \S+ \d+ chars, ret=-?\d+"#,
                                         with: " ", options: .regularExpression)
    }

    /// 走在 TUN 模式的 VPN / 代理里：目标被解析成 Fake-IP，或第一个回复的路由器就是 Fake-IP 段（TRACEROUTE.md §6）。
    static func behindTunnel(target: String, hops: [NetTraceHop]) -> Bool {
        if NetCheckLogic.isFakeIP(target) { return true }
        guard let firstAddress = hops.lazy.compactMap({ $0.addresses.first }).first else { return false }
        return NetCheckLogic.isFakeIP(firstAddress)
    }

    /// `route -n get <ip>` 输出里的出口网卡（`  interface: utun5`）。没有就 nil。
    static func routeInterface(_ output: String) -> String? {
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("interface:") else { continue }
            let name = trimmed.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : name
        }
        return nil
    }

    /// 隧道网卡：Tailscale / WireGuard / 各家 VPN 与代理的 TUN 模式（utun）、IPsec、PPP（L2TP / PPTP）、tun / tap。
    static func isTunnelInterface(_ name: String) -> Bool {
        ["utun", "ipsec", "ppp", "tun", "tap"].contains { prefix in
            name.hasPrefix(prefix) && name.dropFirst(prefix.count).allSatisfy(\.isNumber)
        }
    }

    /// 第一个回复的路由器反查到 `*.ts.net`：走的是 Tailscale 出口节点，返回它的机器名（第一段）。
    static func tailscaleExitNode(_ hops: [NetTraceHop], names: [String: String]) -> String? {
        guard let first = hops.lazy.compactMap({ $0.addresses.first }).first,
              var name = names[first]?.lowercased() else { return nil }
        if name.hasSuffix(".") { name.removeLast() }
        guard name.hasSuffix(".ts.net"), let machine = name.split(separator: ".").first else { return nil }
        return String(machine)
    }

    /// 11.0.0.0/8 且归属查出来是美国国防部（AS749）：很多云厂商拿这段当机房内部地址，登记信息（国家、城市、国防部）都不代表真在那儿，
    /// 归属整行换成一句短的（TRACEROUTE.md §6）。ASN 不是 749 的照常显示。
    static func isDoDRegistered(_ address: String, asn: Int?) -> Bool {
        asn == 749 && NetCheckLogic.ipv4Bytes(stripScope(address))?.first == 11
    }

    /// 不外查归属的地址：局域网、运营商 NAT、Fake-IP……（`NetCheckLogic.isPublic` 为假）
    /// 在 IP 检测的公网判断之外，再排除路由器上常见、那边没收的几段（只在这里用，不改 IP 检测的口径）：
    /// 192.0.0.0/24（DS-Lite / 464XLAT 的 B4、AFTR）、fec0::/10（站点本地），以及内嵌 IPv4 的 IPv6
    /// （NAT64 `64:ff9b::/96`、6to4 `2002::/16`、IPv4 兼容 `::a.b.c.d`）按里面那个 IPv4 判断。
    static func isLocal(_ address: String) -> Bool {
        let address = stripScope(address)
        if let b = NetCheckLogic.ipv4Bytes(address) {
            if b[0] == 192 && b[1] == 0 && b[2] == 0 { return true }
            return !NetCheckLogic.isPublic(address)
        }
        if let b = NetCheckLogic.ipv6Bytes(address) {
            if b[0] == 0xfe && (b[1] & 0xc0) == 0xc0 { return true }
            let embedded: [UInt8]?
            if Array(b[0..<4]) == [0x00, 0x64, 0xff, 0x9b], b[4..<12].allSatisfy({ $0 == 0 }) {
                embedded = Array(b[12..<16])
            } else if b[0] == 0x20 && b[1] == 0x02 {
                embedded = Array(b[2..<6])
            } else if b[0..<12].allSatisfy({ $0 == 0 }), b[12] != 0 {
                // IPv4 兼容（`::10.0.0.1`）；`::`、`::1` 这类第 13 字节是 0 的不算
                embedded = Array(b[12..<16])
            } else {
                embedded = nil
            }
            if let embedded {
                return isLocal(embedded.map(String.init).joined(separator: "."))
            }
        }
        return !NetCheckLogic.isPublic(address)
    }

    /// 三次延迟：`5.7  6.1  *`，带标记的写在数字后（`3.0 !H`）。
    static func probesText(_ hop: NetTraceHop) -> String {
        hop.probes.map { probe in
            guard let rtt = probe.rtt else { return "*" }
            return ([NetSpeedFormat.milliseconds(rtt)] + probe.flags).joined(separator: " ")
        }.joined(separator: "  ")
    }

    /// 复制用的文本：一跳一行，一跳多个地址时续行缩进。`describe` 给每个地址后面的说明（主机名、归属），没有就空串。
    static func reportLines(_ hops: [NetTraceHop], describe: (String) -> String) -> [String] {
        hops.flatMap { hop -> [String] in
            let number = String(format: "%2d", hop.index)
            let probes = probesText(hop)
            let addresses = hop.addresses
            guard let first = addresses.first else { return ["\(number)  \(probes)"] }
            let averageText = hop.average.map { "  avg \(NetSpeedFormat.milliseconds($0)) ms" } ?? ""
            var lines = ["\(number)  \(entry(first, describe))  \(probes)\(averageText)"]
            for other in addresses.dropFirst() {
                lines.append("    \(entry(other, describe))")
            }
            return lines
        }
    }

    private static func entry(_ address: String, _ describe: (String) -> String) -> String {
        let detail = describe(address)
        return detail.isEmpty ? address : "\(address)  \(detail)"
    }
}
