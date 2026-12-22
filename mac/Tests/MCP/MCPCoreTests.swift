import XCTest

final class MCPCoreTests: XCTestCase {
    func testNegotiatesKnownVersionAndFallsBackToOldest() {
        XCTAssertEqual(MCPProtocol.negotiate("2025-06-18"), "2025-06-18")
        XCTAssertEqual(MCPProtocol.negotiate("2026-07-28"), "2024-11-05")
        XCTAssertEqual(MCPProtocol.negotiate(nil), "2024-11-05")
    }

    func testBearerParsing() {
        XCTAssertEqual(MCPProtocol.bearer("Bearer abc"), "abc")
        XCTAssertEqual(MCPProtocol.bearer("bearer  abc "), "abc")
        XCTAssertNil(MCPProtocol.bearer("Basic abc"))
        XCTAssertNil(MCPProtocol.bearer("Bearer "))
        XCTAssertNil(MCPProtocol.bearer(nil))
    }

    private let others = """
    model = "gpt"

    [mcp_servers.docs]
    url = "https://example.com"

    [mcp_servers.baobox-computer-use-extra]
    command = "x"
    """

    func testCodexBlockRemovesChildTablesAndKeepsOthers() {
        let added = CodexMCPBlock.adding("baobox-computer-use", url: "http://127.0.0.1:9292/mcp",
                                         headers: ["Authorization": "Bearer t"], to: others)
        XCTAssertTrue(added.contains("[mcp_servers.baobox-computer-use.http_headers]\nAuthorization = \"Bearer t\""))
        let removed = CodexMCPBlock.removing("baobox-computer-use", from: added)
        XCTAssertFalse(removed.contains("Bearer"))
        XCTAssertTrue(removed.contains("[mcp_servers.docs]"))
        // 名字只是前缀相同的不能误删。
        XCTAssertTrue(removed.contains("[mcp_servers.baobox-computer-use-extra]\ncommand = \"x\""))
    }

    func testCodexBlockAddingTwiceLeavesOneBlock() {
        let once = CodexMCPBlock.adding("n", url: "u1", headers: ["A": "1"], to: others)
        let twice = CodexMCPBlock.adding("n", url: "u2", headers: ["A": "2"], to: once)
        XCTAssertEqual(twice.components(separatedBy: "[mcp_servers.n]").count, 2)
        XCTAssertFalse(twice.contains("u1"))
        XCTAssertTrue(twice.contains("A = \"2\""))
    }

    func testCodexBlockInMiddleKeepsFollowingTables() {
        let text = "[mcp_servers.n]\nurl = \"u\"\n[mcp_servers.n.http_headers]\nA = \"1\"\n[tui]\ntheme = \"x\"\n"
        XCTAssertEqual(CodexMCPBlock.removing("n", from: text), "[tui]\ntheme = \"x\"\n")
    }

    func testCodexBlockKeepsCommentsAndReadsUnusualHeaders() {
        // 后面那段的注释是别人的。
        XCTAssertEqual(CodexMCPBlock.removing("n", from: "[mcp_servers.n]\nurl = \"u\"\n\n# mine\n[tui]\n"), "# mine\n[tui]\n")
        // 行尾注释、引号、子段、CRLF 都要认得。
        XCTAssertEqual(CodexMCPBlock.removing("n", from: "a = 1\r\n[mcp_servers.n] # x\r\nurl = \"u\"\r\n[tui]\r\n"), "a = 1\r\n[tui]\r\n")
        XCTAssertEqual(CodexMCPBlock.removing("a.b", from: "[mcp_servers.\"a.b\"]\nx = 1\n[mcp_servers.\"a.b\".env]\ny = 1\n[mcp_servers.a]\n"),
                       "[mcp_servers.a]\n")
        XCTAssertEqual(CodexMCPBlock.headerPath("[ a . \"b.c\" . d ] # e"), ["a", "b.c", "d"])
        XCTAssertNil(CodexMCPBlock.headerPath("[\"x\", \"y\"],"))
    }

    private func outcome(_ text: String) -> String {
        switch MCPHTTPRequest.parse(Data(text.utf8)) {
        case .incomplete: return "incomplete"
        case .rejected(let status): return status
        case .complete(let request): return "\(request.method) \(String(decoding: request.body, as: UTF8.self))"
        }
    }

    func testHTTPRequestParsingNeverTraps() {
        XCTAssertEqual(outcome("POST /mcp HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}extra"), "POST {}")
        XCTAssertEqual(outcome("POST /mcp HTTP/1.1\r\nContent-Length: 5\r\n\r\n{}"), "incomplete")
        XCTAssertEqual(outcome("POST /mcp HTTP/1.1\r\n"), "incomplete")
        for bad in ["-5", "abc", "99999999999999999999999"] {
            XCTAssertEqual(outcome("POST /mcp HTTP/1.1\r\nContent-Length: \(bad)\r\n\r\n{}"), "400 Bad Request")
        }
        XCTAssertEqual(outcome("POST /mcp HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n"), "413 Content Too Large")
        XCTAssertEqual(outcome(String(repeating: "a", count: 40_000)), "431 Request Header Fields Too Large")
    }

    func testEditingBrokenJSONConfigLeavesItAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("c.json")
        let broken = "{ \"projects\": { \"a\": 1, }, , }"
        try broken.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ClaudeJSONFile.mutate(file) { $0["mcpServers"] = [String: Any]() })
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), broken)
        try "{ \"projects\": 1 }".write(to: file, atomically: true, encoding: .utf8)
        try ClaudeJSONFile.mutate(file) { $0["x"] = 2 }
        XCTAssertEqual(Set(ClaudeJSONFile.load(file).keys), ["projects", "x"])
        // 没有文件、空文件：照常新建。
        try "\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNoThrow(try ClaudeJSONFile.mutate(file) { $0["x"] = 2 })
        XCTAssertNoThrow(try ClaudeJSONFile.mutate(folder.appendingPathComponent("new.json")) { $0["x"] = 2 })
    }
}
