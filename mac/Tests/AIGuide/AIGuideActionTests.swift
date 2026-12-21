import XCTest

final class AIGuideActionTests: XCTestCase {
    func testRefusedApps() {
        for (id, title) in [("com.apple.systempreferences", "隐私与安全性"), ("com.apple.systempreferences", "Privacy & Security"), ("com.apple.systempreferences", nil)] as [(String, String?)] {
            XCTAssertNotNil(GuideActionPolicy.appRefusal(bundleID: id, windowTitle: title), id)
        }
        for (id, title) in [("com.brave.Browser", "Privacy policy"), ("com.apple.Notes", nil), ("com.microsoft.VSCode", nil), ("com.apple.Terminal", nil), ("com.1password.1password", nil),
                            ("com.apple.systempreferences", "显示器")] as [(String, String?)] {
            XCTAssertNil(GuideActionPolicy.appRefusal(bundleID: id, windowTitle: title), id)
        }
    }

    func testOnlyIrreversibleActionsAreConfirmed() {
        for name in ["Delete", "Send message", "删除", "发送", "确认付款", "移到废纸篓", "Buy now"] {
            XCTAssertEqual(GuideActionPolicy.click(name: name, role: "AXButton"), .confirm, name)
        }
        for name in ["Sender", "New Tab", "导出", "Postpone", "确定", "Allow", nil] {
            XCTAssertEqual(GuideActionPolicy.click(name: name, role: "AXButton"), .allowed, name ?? "-")
        }
        XCTAssertEqual(GuideActionPolicy.click(name: "发送给张三", role: "AXTextArea"), .allowed)
    }

    /// 能用密码管理器登录，但不能自己打密码。
    func testPasswordFields() throws {
        guard case .forbidden = GuideActionPolicy.type(role: "AXTextField", secure: true) else { return XCTFail("password") }
        XCTAssertEqual(GuideActionPolicy.click(name: "密码", role: "AXTextField"), .allowed)
        func press(_ keys: String) throws -> GuideActionPolicy.Verdict { GuideActionPolicy.press(try GuideKey(parsing: keys), inPassword: true, bundleID: "a") }
        for keys in ["return", "tab", "down", "escape", "cmd+v", "cmd+a"] { XCTAssertEqual(try press(keys), .allowed, keys) }
        for keys in ["a", "shift+a", "opt+a", "1", "space"] {
            guard case .forbidden = try press(keys) else { return XCTFail(keys) }
        }
        XCTAssertEqual(GuideActionPolicy.type(role: "AXTextField", secure: false), .allowed)
        guard case .forbidden = GuideActionPolicy.type(role: "AXButton", secure: false) else { return XCTFail("not a field") }
        // 邮件正文这类认不准的让它试；按钮、列表、密码框不行。
        for role in ["AXWebArea", "AXGroup", ""] { XCTAssertTrue(GuideActionPolicy.maybeText(role: role, secure: false), role) }
        for role in ["AXButton", "AXTable", "AXTextField"] { XCTAssertFalse(GuideActionPolicy.maybeText(role: role, secure: false), role) }
        XCTAssertFalse(GuideActionPolicy.maybeText(role: "AXGroup", secure: true))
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

    // MARK: - 只说变化

    private func element(_ name: String, value: String? = nil, x: CGFloat = 0, place: GuideElement.Place = .window) -> GuideElement {
        GuideElement(role: "AXButton", name: name, value: value, frameCG: CGRect(x: x, y: 0, width: 10, height: 10), place: place)
    }

    func testChangesKeepOldIDs() {
        typealias C = GuideChanges<Int>
        let old: [C.Entry?] = [.init(key: 1, element: element("a")), .init(key: 2, element: element("b", value: "1")), .init(key: 3, element: element("c"))]
        // a 只是挪了位置；b 的值变了；c 没了；d 是新的，排在最前面。
        let new: [C.Entry] = [.init(key: 4, element: element("d")), .init(key: 1, element: element("a", x: 50)), .init(key: 2, element: element("b", value: "2"))]
        let changes = C(old: old, new: new)
        XCTAssertEqual(changes.merged, [1, 2, nil, 0])
        XCTAssertEqual([changes.added, changes.changed, changes.gone], [[3], [1], [2]])
        XCTAssertFalse(changes.isMostlyNew)
        let text = GuideText.changes(changes, snapshot: 7, windowID: 9, title: "T", window: .zero,
                                     elements: changes.merged.map { $0.map { new[$0].element } }, goneNames: ["c"])
        XCTAssertTrue(text.contains("s7e2 button \"b\" value \"2\"") && text.contains("s7e4 button \"d\"") && text.contains("Gone: \"c\""), text)
        XCTAssertFalse(text.contains("s7e1 "), text)
        // 再比一次：没了的空位不动，也不再报一遍。
        let again = C(old: changes.merged.map { $0.map { new[$0] } }, new: new)
        XCTAssertEqual(again.merged, [1, 2, nil, 0])
        XCTAssertTrue(again.added.isEmpty && again.changed.isEmpty && again.gone.isEmpty)
    }

    func testANewPageIsSentWhole() {
        typealias C = GuideChanges<Int>
        let entries = { (range: Range<Int>) in range.map { C.Entry(key: $0, element: self.element("\($0)")) } }
        XCTAssertTrue(C(old: entries(0..<100), new: entries(200..<300)).isMostlyNew)
        XCTAssertFalse(C(old: entries(0..<100), new: entries(0..<130)).isMostlyNew)
    }

    /// Brave 全屏：标签栏 1512×75 贴在网页 1512×834 上面。
    func testFullScreenToolbar() {
        let main = CGRect(x: 0, y: 148, width: 1512, height: 834)
        XCTAssertTrue(GuideGeometry.isToolbar(CGRect(x: 0, y: 73, width: 1512, height: 75), of: main))
        XCTAssertFalse(GuideGeometry.isToolbar(CGRect(x: 100, y: 73, width: 600, height: 75), of: main))
        XCTAssertFalse(GuideGeometry.isToolbar(main, of: main))
    }

    func testTypeTargets() throws {
        XCTAssertEqual(try TypeArguments(["app": "Brave", "text": "a", "enter": true]).target, .cursor(app: "Brave"))
        XCTAssertTrue(try TypeArguments(["app": "Brave", "text": "a", "enter": true]).enter)
        XCTAssertThrowsError(try TypeArguments(["text": "a"]))
    }

    func testClickTargetsAndCharacterKeys() throws {
        XCTAssertEqual(try ClickArguments(["window": 5, "x": 10, "y": 20.5]).target, .spot(window: 5, CGPoint(x: 10, y: 20.5)))
        XCTAssertThrowsError(try ClickArguments(["window": 5, "x": 10]))
        XCTAssertEqual(try PressArguments(["app": "a", "keys": "up", "window": 7]).window, 7)
        for (keys, isCharacter) in [("a", true), ("2", true), ("shift+a", true), ("cmd+a", false), ("return", false), ("up", false)] {
            XCTAssertEqual(try GuideKey(parsing: keys).isCharacter, isCharacter, keys)
        }
        // 全屏 Brave：标签页 40、地址栏 75、网页 834，一条一条往上并。
        let page = CGRect(x: 0, y: 148, width: 1512, height: 834), bar = CGRect(x: 0, y: 73, width: 1512, height: 75), tabs = CGRect(x: 0, y: 33, width: 1512, height: 40)
        XCTAssertTrue(GuideGeometry.isToolbar(tabs, of: page.union(bar)))
        XCTAssertFalse(GuideGeometry.isToolbar(CGRect(x: 0, y: 33, width: 1512, height: 151), of: page))
    }
}
