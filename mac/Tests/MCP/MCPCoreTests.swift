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

    [mcp_servers.baobox-guide-extra]
    command = "x"
    """

    func testCodexBlockRemovesChildTablesAndKeepsOthers() {
        let added = CodexMCPBlock.adding("baobox-guide", url: "http://127.0.0.1:9292/mcp",
                                         headers: ["Authorization": "Bearer t"], to: others)
        XCTAssertTrue(added.contains("[mcp_servers.baobox-guide.http_headers]\nAuthorization = \"Bearer t\""))
        let removed = CodexMCPBlock.removing("baobox-guide", from: added)
        XCTAssertFalse(removed.contains("Bearer"))
        XCTAssertTrue(removed.contains("[mcp_servers.docs]"))
        // 名字只是前缀相同的不能误删。
        XCTAssertTrue(removed.contains("[mcp_servers.baobox-guide-extra]\ncommand = \"x\""))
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
}
