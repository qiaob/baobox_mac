import Foundation
import XCTest

/// 路由追踪：解析 traceroute 输出、按行切、到达 / 连续无回应 / TUN 判断（docs/netcheck/TRACEROUTE.md §3）。
final class NetTraceLogicTests: XCTestCase {

    /// 2026-12-17 本机 `traceroute -n -q 3 -w 1 -m 20 1.1.1.1` 的真实输出（表头在 stderr，这里不含）。
    private let realOutput = """
     1  * * *
     2  172.25.7.12  5.666 ms  5.683 ms  5.845 ms
     3  192.168.88.1  5.995 ms  6.120 ms  6.318 ms
     4  128.106.102.25  6.995 ms  5.805 ms  7.819 ms
     5  165.21.193.22  8.881 ms *  8.654 ms
    13  172.69.117.39  7.783 ms
        172.69.117.60  8.086 ms  7.430 ms
    14  172.69.117.57  8.767 ms * *
    15  1.1.1.1  70.220 ms  10.021 ms  9.718 ms
    """

    private func parse(_ text: String) -> [NetTraceHop] {
        var parser = NetTraceParser()
        text.split(separator: "\n", omittingEmptySubsequences: false).forEach { parser.consume(String($0)) }
        return parser.hops
    }

    func testParsesRealOutput() {
        let hops = parse(realOutput)
        XCTAssertEqual(hops.map(\.index), [1, 2, 3, 4, 5, 13, 14, 15])

        XCTAssertEqual(hops[0].probes, [.timeout, .timeout, .timeout])
        XCTAssertTrue(hops[0].silent)
        XCTAssertEqual(hops[0].addresses, [])

        XCTAssertEqual(hops[1].addresses, ["172.25.7.12"])
        XCTAssertEqual(hops[1].replies.count, 3)
        XCTAssertEqual(hops[1].best ?? 0, 0.005666, accuracy: 1e-9)
        XCTAssertEqual(hops[1].worst ?? 0, 0.005845, accuracy: 1e-9)

        // 中间夹一个超时
        XCTAssertEqual(hops[4].probes.count, 3)
        XCTAssertEqual(hops[4].probes[1], .timeout)
        XCTAssertEqual(hops[4].lossCount, 1)
        XCTAssertEqual(hops[4].average ?? 0, (0.008881 + 0.008654) / 2, accuracy: 1e-9)
        XCTAssertFalse(hops[4].silent)
    }

    func testContinuationLineJoinsPreviousHop() {
        let hops = parse(realOutput)
        let hop = hops[5]
        XCTAssertEqual(hop.index, 13)
        XCTAssertEqual(hop.addresses, ["172.69.117.39", "172.69.117.60"])
        XCTAssertEqual(hop.probes.map(\.address), ["172.69.117.39", "172.69.117.60", "172.69.117.60"])
    }

    func testFlagsAttachToReply() {
        let hops = parse(" 4  10.0.0.1  3.1 ms !H  3.0 ms !H  *")
        XCTAssertEqual(hops.count, 1)
        XCTAssertEqual(hops[0].probes.map(\.flags), [["!H"], ["!H"], []])
        XCTAssertEqual(NetTraceLogic.probesText(hops[0]), "3.1 !H  3.0 !H  *")
    }

    func testIPv6Output() {
        let hops = parse("""
         1  fe80::1%en0  1.234 ms  1.100 ms  1.050 ms
         2  2606:4700:4700::1111  12.5 ms  12.1 ms  11.9 ms
        """)
        XCTAssertEqual(hops.map(\.addresses), [["fe80::1"], ["2606:4700:4700::1111"]])
        XCTAssertTrue(NetTraceLogic.reached(hops, target: "2606:4700:4700::1111"))
    }

    /// 2026-12-17 本机 `traceroute -n -q 3 -w 1 -m 3 -I 172.25.110.254`（本网段不在线的地址）的真实 stdout：
    /// 发包失败的文字夹在跳中间，把后几次探测挤到下一行。
    func testSendErrorsInsideHops() {
        let hops = parse("""
         1  * * *
         2  * *traceroute: wrote 172.25.110.254 48 chars, ret=-1
         *
         3 traceroute: wrote 172.25.110.254 48 chars, ret=-1
         *traceroute: wrote 172.25.110.254 48 chars, ret=-1
         *
        """)
        XCTAssertEqual(hops.map(\.index), [1, 2, 3])
        XCTAssertEqual(hops.map(\.probes.count), [3, 3, 2])
        XCTAssertTrue(hops[0].silent)
        XCTAssertTrue(hops[1].silent)
        // 挤到下一行的回复也不丢
        let withReply = parse(" 4  * *traceroute6: wrote 2001:db8::9 60 chars, ret=-1\n 2001:db8::1  3.0 ms\n")
        XCTAssertEqual(withReply[0].probes.map(\.address), [nil, nil, "2001:db8::1"])
        XCTAssertEqual(NetTraceLogic.removeSendErrors("plain"), "plain")
    }

    func testSendErrorsStillStopForSilence() {
        var text = " 1  10.0.0.1  1.0 ms  1.0 ms  1.0 ms\n"
        for index in 2...7 { text += " \(index)  * *traceroute: wrote 10.0.0.9 48 chars, ret=-1\n *\n" }
        XCTAssertTrue(NetTraceLogic.shouldStopForSilence(parse(text)))
    }

    func testIsLocal() {
        for local in ["10.0.0.1", "172.25.7.12", "192.168.88.1", "100.64.0.1", "198.18.0.1", "192.0.0.1", "192.0.0.2",
                      "fe80::1%en0", "fd00::1", "fec0::1", "64:ff9b::a00:1", "2002:a00:1::1", "::10.0.0.1", "::1"] {
            XCTAssertTrue(NetTraceLogic.isLocal(local), local)
        }
        for publicAddress in ["1.1.1.1", "128.106.102.25", "2606:4700:4700::1111", "64:ff9b::808:808", "2002:808:808::1"] {
            XCTAssertFalse(NetTraceLogic.isLocal(publicAddress), publicAddress)
        }
    }

    func testReachedWithScopedTarget() {
        let hops = parse(" 1  fe80::1  1.0 ms  1.0 ms  1.0 ms")
        XCTAssertTrue(NetTraceLogic.reached(hops, target: "fe80::1%en0"))
    }

    /// 2026-12-17 本机开着 Tailscale 出口节点时 `route -n get 1.1.1.1` 的真实输出。
    func testRouteInterface() {
        let output = """
           route to: 1.1.1.1
        destination: default
               mask: default
          interface: utun5
              flags: <UP,DONE,CLONING,STATIC,GLOBAL>
        """
        XCTAssertEqual(NetTraceLogic.routeInterface(output), "utun5")
        XCTAssertNil(NetTraceLogic.routeInterface("route: writing to routing socket: not in table"))
        for tunnel in ["utun5", "utun0", "ipsec0", "ppp0", "tun1", "tap0"] {
            XCTAssertTrue(NetTraceLogic.isTunnelInterface(tunnel), tunnel)
        }
        for plain in ["en0", "en7", "bridge100", "lo0", "utunx", "pppoe"] {
            XCTAssertFalse(NetTraceLogic.isTunnelInterface(plain), plain)
        }
    }

    func testTailscaleExitNode() {
        let hops = parse(" 1  * * *\n 2  100.64.65.186  8.1 ms  8.9 ms  8.6 ms\n")
        XCTAssertEqual(NetTraceLogic.tailscaleExitNode(hops, names: ["100.64.65.186": "tailscale-exit-stg-1b.tailad04c6.ts.net."]),
                       "tailscale-exit-stg-1b")
        XCTAssertNil(NetTraceLogic.tailscaleExitNode(hops, names: ["100.64.65.186": "router.lan"]))
        XCTAssertNil(NetTraceLogic.tailscaleExitNode(hops, names: [:]))
    }

    func testDoDRegistered() {
        XCTAssertTrue(NetTraceLogic.isDoDRegistered("11.74.195.117", asn: 749))
        // 11.x 但归属不是国防部：照常显示
        XCTAssertFalse(NetTraceLogic.isDoDRegistered("11.74.195.117", asn: 16509))
        XCTAssertFalse(NetTraceLogic.isDoDRegistered("11.74.195.117", asn: nil))
        XCTAssertFalse(NetTraceLogic.isDoDRegistered("110.74.195.117", asn: 749))
        XCTAssertFalse(NetTraceLogic.isDoDRegistered("2606:4700::11", asn: 749))
    }

    func testIgnoresHeaderAndErrors() {
        var parser = NetTraceParser()
        XCTAssertFalse(parser.consume("traceroute to 1.1.1.1 (1.1.1.1), 30 hops max, 48 byte packets"))
        XCTAssertFalse(parser.consume("connect: No route to host"))
        XCTAssertFalse(parser.consume(""))
        // 还没有跳时，地址开头的行不算续行
        XCTAssertFalse(parser.consume("    10.0.0.1  1.0 ms"))
        XCTAssertTrue(parser.hops.isEmpty)
    }

    func testReached() {
        let hops = parse(realOutput)
        XCTAssertTrue(NetTraceLogic.reached(hops, target: "1.1.1.1"))
        XCTAssertFalse(NetTraceLogic.reached(hops, target: "8.8.8.8"))
    }

    func testSilentTail() {
        // 2026-12-17 追 github.com：第 12–15 跳连续 4 跳不回，第 16 跳到达 —— 门槛不能低于 5，取 6 留余量
        var text = " 1  10.0.0.1  1.0 ms  1.0 ms  1.0 ms\n"
        for index in 2...6 { text += " \(index)  * * *\n" }
        XCTAssertEqual(NetTraceLogic.silentTail(parse(text)), 5)
        XCTAssertFalse(NetTraceLogic.shouldStopForSilence(parse(text)))
        text += " 7  * * *\n"
        XCTAssertTrue(NetTraceLogic.shouldStopForSilence(parse(text)))
        // 回了一次就不算
        XCTAssertEqual(NetTraceLogic.silentTail(parse(text + " 8  * 9.0 ms *\n")), 0)
    }

    func testIncompleteHopIsNotSilent() {
        // 换地址时第一行只带一次探测：还没做完的跳不算「完全没回」
        let hops = parse(" 1  *")
        XCTAssertFalse(hops[0].silent)
    }

    func testBehindTunnel() {
        XCTAssertTrue(NetTraceLogic.behindTunnel(target: "198.18.0.42", hops: []))
        let tun = parse(" 1  * * *\n 2  198.18.0.1  0.5 ms  0.4 ms  0.4 ms\n")
        XCTAssertTrue(NetTraceLogic.behindTunnel(target: "1.1.1.1", hops: tun))
        XCTAssertFalse(NetTraceLogic.behindTunnel(target: "1.1.1.1", hops: parse(realOutput)))
    }

    func testPickAddressPrefersIPv4() {
        XCTAssertEqual(NetTraceLogic.pickAddress(["2606:4700::6810:84e5", "104.16.132.229"]), "104.16.132.229")
        XCTAssertEqual(NetTraceLogic.pickAddress(["2606:4700::6810:84e5"]), "2606:4700::6810:84e5")
        XCTAssertNil(NetTraceLogic.pickAddress([]))
    }

    func testTarget() {
        XCTAssertEqual(NetTraceLogic.target("2606:4700:4700::1111")?.host, "2606:4700:4700::1111")
        XCTAssertEqual(NetTraceLogic.target("2606:4700:4700::1111")?.isLiteral, true)
        XCTAssertEqual(NetTraceLogic.target(" [2606:4700:4700::1111] ")?.host, "2606:4700:4700::1111")
        XCTAssertEqual(NetTraceLogic.target("[2606:4700:4700::1111]:443")?.host, "2606:4700:4700::1111")
        // 链路本地保留作用域：traceroute6 要靠它选网卡
        XCTAssertEqual(NetTraceLogic.target("fe80::1%en0")?.host, "fe80::1%en0")
        XCTAssertEqual(NetTraceLogic.target("1.1.1.1")?.isLiteral, true)
        XCTAssertEqual(NetTraceLogic.target("https://github.com/qiaob")?.host, "github.com")
        XCTAssertEqual(NetTraceLogic.target("github.com")?.isLiteral, false)
        XCTAssertEqual(NetTraceLogic.target("example.com:8080")?.host, "example.com")
        XCTAssertNil(NetTraceLogic.target("not a host"))
        XCTAssertNil(NetTraceLogic.target(""))
    }

    func testArguments() {
        XCTAssertEqual(NetTracePlan.arguments(target: "1.1.1.1", proto: .icmp),
                       ["-n", "-q", "3", "-w", "2", "-m", "30", "-I", "1.1.1.1"])
        XCTAssertEqual(NetTracePlan.arguments(target: "1.1.1.1", proto: .udp),
                       ["-n", "-q", "3", "-w", "2", "-m", "30", "1.1.1.1"])
        XCTAssertEqual(NetTracePlan.executable(ipv6: true), "/usr/sbin/traceroute6")
    }

    func testLineBufferSplitsAcrossChunks() {
        var buffer = NetTraceLineBuffer()
        XCTAssertEqual(buffer.append(Data(" 1  * *".utf8)), [])
        XCTAssertEqual(buffer.append(Data(" *\n 2  10.0".utf8)), [" 1  * * *"])
        XCTAssertEqual(buffer.append(Data(".0.1  1.0 ms\r\n".utf8)), [" 2  10.0.0.1  1.0 ms"])
        XCTAssertEqual(buffer.append(Data(" 3  *".utf8)), [])
        XCTAssertEqual(buffer.flush(), [" 3  *"])
        XCTAssertEqual(buffer.flush(), [])
    }

    func testReportLines() {
        let hops = parse(realOutput)
        let lines = NetTraceLogic.reportLines(Array(hops[0...1]) + [hops[5]]) { address in
            address == "172.25.7.12" ? "LAN" : ""
        }
        XCTAssertEqual(lines, [
            " 1  *  *  *",
            " 2  172.25.7.12  LAN  5.7  5.7  5.8  avg 5.7 ms",
            "13  172.69.117.39  7.8  8.1  7.4  avg 7.8 ms",
            "    172.69.117.60",
        ])
    }
}
