import XCTest

final class AIGuideActionTests: XCTestCase {
    func testRefusedApps() {
        for (id, title) in [("com.apple.Terminal", nil), ("io.appmakes.otty", nil), ("com.1password.1password", nil), ("com.apple.Passwords", nil),
                            ("com.apple.systempreferences", "隐私与安全性"), ("com.apple.systempreferences", "Privacy & Security")] as [(String, String?)] {
            XCTAssertNotNil(GuideActionPolicy.appRefusal(bundleID: id, windowTitle: title), id)
        }
        for (id, title) in [("com.brave.Browser", "Privacy policy"), ("com.apple.Notes", nil), ("com.microsoft.VSCode", nil),
                            ("com.apple.systempreferences", "显示器")] as [(String, String?)] {
            XCTAssertNil(GuideActionPolicy.appRefusal(bundleID: id, windowTitle: title), id)
        }
    }

    func testOnlyIrreversibleActionsAreConfirmed() {
        for name in ["Delete", "Send message", "删除", "发送", "确认付款", "移到废纸篓", "Buy now"] {
            XCTAssertEqual(GuideActionPolicy.click(name: name, role: "AXButton", secure: false), .confirm, name)
        }
        for name in ["Sender", "New Tab", "导出", "Postpone", "确定", "Allow", nil] {
            XCTAssertEqual(GuideActionPolicy.click(name: name, role: "AXButton", secure: false), .allowed, name ?? "-")
        }
        XCTAssertEqual(GuideActionPolicy.click(name: "发送给张三", role: "AXTextArea", secure: false), .allowed)
    }

    func testPasswordFieldsAreOffLimits() throws {
        guard case .forbidden = GuideActionPolicy.click(name: "x", role: "AXTextField", secure: true),
              case .forbidden = GuideActionPolicy.type(role: "AXTextField", secure: true),
              case .forbidden = GuideActionPolicy.press(try GuideKey(parsing: "a"), inPassword: true, bundleID: "a") else { return XCTFail("password") }
        XCTAssertEqual(GuideActionPolicy.type(role: "AXTextField", secure: false), .allowed)
        guard case .forbidden = GuideActionPolicy.type(role: "AXButton", secure: false) else { return XCTFail("not a field") }
    }

    func testPress() throws {
        func press(_ keys: String, _ app: String = "com.brave.Browser") throws -> GuideActionPolicy.Verdict {
            GuideActionPolicy.press(try GuideKey(parsing: keys), inPassword: false, bundleID: app)
        }
        for keys in ["cmd+t", "return", "delete", "cmd+v", "space"] { XCTAssertEqual(try press(keys), .allowed, keys) }
        XCTAssertEqual(try press("cmd+delete"), .confirm)
        XCTAssertEqual(try press("return", "com.tinyspeck.slackmacgap"), .confirm)
    }

    func testKeyParsing() throws {
        let key = try GuideKey(parsing: "Shift+Command+T")
        XCTAssertEqual(key.code, 0x11)
        XCTAssertEqual(key.text, "shift+cmd+t")
        XCTAssertEqual(try GuideKey.sequence("down  Down enter").map(\.text), ["down", "down", "return"])
        for bad in ["", "hello", "foo+a", "cmd+", Array(repeating: "up", count: 21).joined(separator: " ")] {
            XCTAssertThrowsError(try GuideKey.sequence(bad), bad)
        }
    }

    func testArguments() throws {
        XCTAssertTrue(try ClickArguments(["element": "s1e2", "button": "right"]).right)
        XCTAssertThrowsError(try ClickArguments(["element": "x"]))
        XCTAssertThrowsError(try ClickArguments(["element": "s1e2", "button": "right", "double": true]))
        XCTAssertEqual(try TypeArguments(["element": "s1e2", "text": "a\r\nb\u{1B}c\t"]).text, "a\nbc\t")
        XCTAssertThrowsError(try TypeArguments(["element": "s1e2", "text": ""]))
        XCTAssertThrowsError(try TypeArguments(["element": "s1e2", "text": String(repeating: "a", count: 5001)]))
        XCTAssertEqual(try ScrollArguments(["element": "s1e2"]).dy, -500)
        XCTAssertEqual(try ScrollArguments(["element": "s1e2", "direction": "left", "amount": 30]).dx, 30)
        XCTAssertThrowsError(try ScrollArguments(["element": "s1e2", "amount": 999_999]))
        XCTAssertThrowsError(try PressArguments(["keys": "a"]))
    }
}
