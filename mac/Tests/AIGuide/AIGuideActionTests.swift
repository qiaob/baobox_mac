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

    func testRegionArguments() throws {
        XCTAssertNil(try GuideRegion.parse([:]))
        XCTAssertNil(try GuideRegion.parse(["read_region": NSNull(), "read_grid": NSNull()]))
        XCTAssertThrowsError(try GuideRegion.parse(["read_grid": [4, 4]]))
        for bad in [[1, 2, 3], [0, 0, 4, 4]] as [[Any]] { XCTAssertThrowsError(try GuideRegion.parse(["read_region": bad])) }
        XCTAssertThrowsError(try GuideRegion.parse(["read_region": [1, 2, "x", 90]]))
        for bad in [[4], [0, 4], [4, 21], [1.5, 2]] as [[Any]] {
            XCTAssertThrowsError(try GuideRegion.parse(["read_region": [0, 0, 80, 80], "read_grid": bad]))
        }
        let region = try GuideRegion.parse(["read_region": "[870, 255, 280, 280]", "read_grid": [4, 5]])
        XCTAssertEqual(region, GuideRegion(rect: CGRect(x: 870, y: 255, width: 280, height: 280), grid: .init(columns: 4, rows: 5)))
        XCTAssertEqual(try PressArguments(["app": "a", "keys": "up", "read_region": [0, 0, 80, 80]]).region?.grid, nil)
    }

    func testGridCells() {
        let grid = GuideRegion.Grid(columns: 2, rows: 2)
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> CGRect { CGRect(x: x, y: y, width: width, height: 0.1) }
        XCTAssertEqual(grid.place([("8", box(0.2, 0.2, 0.05)), ("64", box(0.7, 0.7, 0.1))]), ["8", nil, nil, "64"])
        // 两格连成一段的不要，两格都留给单独认。
        XCTAssertEqual(grid.place([("8 64", box(0.1, 0.2, 0.8)), ("2", box(0.7, 0.7, 0.1))]), [nil, nil, nil, "2"])
        XCTAssertEqual(grid.text(["8", ".", "?", "64"]), "8 | .\n? | 64")
        XCTAssertEqual(grid.cell(3), CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
    }

    func testInk() {
        var pixels = [UInt8](repeating: 200, count: 20 * 20 * 4)
        let all = CGRect(x: 0, y: 0, width: 20, height: 20)
        XCTAssertNil(GuideInk.bounds(pixels, width: 20, area: all))
        for x in 5..<15 { pixels[(10 * 20 + x) * 4] = 40 }
        XCTAssertEqual(GuideInk.bounds(pixels, width: 20, area: all), CGRect(x: 5, y: 10, width: 10, height: 1))
        XCTAssertNil(GuideInk.bounds(pixels, width: 20, area: CGRect(x: 0, y: 0, width: 20, height: 8)))
        // 大格子里的一小横也是东西；贴着边的不是。
        var dash = [UInt8](repeating: 200, count: 200 * 200 * 4)
        for x in 20..<30 { dash[(100 * 200 + x) * 4] = 40 }
        XCTAssertNotNil(GuideInk.bounds(dash, width: 200, area: CGRect(x: 0, y: 0, width: 200, height: 200)))
        XCTAssertNil(GuideInk.bounds(dash, width: 200, area: CGRect(x: 25, y: 0, width: 170, height: 200)))
        XCTAssertNil(GuideInk.bounds(pixels, width: 20, area: CGRect(x: 0, y: 0, width: 40, height: 40)))
        // 中间的横线是内容，不动；左边混进来的缝去掉。
        XCTAssertEqual(GuideInk.trimmed(pixels, width: 20, area: all), all)
        for y in 0..<20 { pixels[(y * 20 + 1) * 4] = 40 }
        XCTAssertEqual(GuideInk.trimmed(pixels, width: 20, area: all), CGRect(x: 3, y: 0, width: 17, height: 20))
    }

    func testStepArguments() throws {
        let steps = try GuideStep.parse([["do": "type", "name": "姓名", "text": "张三"], ["do": "type", "text": "x"], ["do": "check", "name": "同意", "on": false],
                                         ["do": "wait", "text": "好", "seconds": 99], ["do": "click", "element": "s3e4"]])
        XCTAssertEqual(steps[0].action, .type(.init(which: .name("姓名")), text: "张三", replace: true, enter: false))
        XCTAssertEqual(steps[1].action, .type(nil, text: "x", replace: false, enter: false))
        XCTAssertEqual(steps[2].action, .check(.init(which: .name("同意")), on: false))
        XCTAssertEqual(steps[3].action, .wait(text: "好", gone: false, seconds: 30))
        XCTAssertEqual(steps[4].action, .click(.init(which: .id(GuideElementID(snapshot: 3, index: 4)))))
        for bad in [[:], ["do": "fly"], ["do": "click"], ["do": "choose", "name": "a"], ["do": "type", "name": "a"], ["do": "press", "keys": "nokey+x"],
                    ["do": "click", "name": "a", "nth": 0]] as [[String: Any]] {
            XCTAssertThrowsError(try GuideStep.parse([["do": "press", "keys": "tab"], bad])) { XCTAssertTrue(($0 as? GuideArgumentError)?.message.contains("Step 2") == true) }
        }
        XCTAssertThrowsError(try GuideStep.parse([]))
        XCTAssertThrowsError(try GuideStep.parse(Array(repeating: ["do": "press", "keys": "tab"], count: 31)))
    }

    func testFinder() {
        func element(_ role: String, _ name: String?, _ x: CGFloat = 0, _ y: CGFloat = 0, _ place: GuideElement.Place = .window) -> GuideElement {
            GuideElement(role: role, name: name, value: nil, frameCG: CGRect(x: x, y: y, width: 80, height: 20), place: place)
        }
        func find(_ name: String, _ want: GuideFinder.Want = .any, role: String? = nil, nth: Int? = nil, in elements: [GuideElement?]) -> GuideFinder.Found {
            GuideFinder.find(.init(which: .name(name), role: role, nth: nth), want: want, in: elements)
        }
        // 完全一样的优先于包含；按钮优先于同名的字；看得见的优先。
        XCTAssertEqual(find("保存", in: [element("AXButton", "保存并关闭"), nil, element("AXButton", "保存")]), .one(2))
        XCTAssertEqual(find("save", in: [element("AXStaticText", "Save"), element("AXButton", "Save…")]), .one(1))
        XCTAssertEqual(find("Next", in: [element("AXButton", "Next", 0, 0, .offscreen), element("AXButton", "Next")]), .one(1))
        // 分不出就不猜。
        let two = [element("AXButton", "删除"), element("AXButton", "删除", 0, 50), element("AXLink", "删除")]
        XCTAssertEqual(find("删除", in: two), .several([0, 1, 2]))
        XCTAssertEqual(find("删除", nth: 2, in: two), .one(1))
        XCTAssertEqual(find("删除", nth: 9, in: two), .none)
        XCTAssertEqual(find("删除", role: "link", in: two), .one(2))
        XCTAssertEqual(find("下一步", in: [element("AXGroup", "下一步"), element("AXButton", "下一步")]), .one(1))
        let row = [element("AXStaticText", "李四", 100, 50), element("AXStaticText", "张三", 0, 50), element("AXStaticText", "别的行", 0, 90)]
        XCTAssertEqual(GuideFinder.rowText(of: two[1], in: row), "张三 | 李四")
        // 按钮里的字和按钮同名，说一遍没有用。
        XCTAssertEqual(GuideFinder.rowText(of: two[1], in: row + [element("AXStaticText", "删除", 0, 50)]), "张三 | 李四")
        // 打开的菜单里的选项优先；下拉框自己不算选项。
        XCTAssertEqual(find("上海", .option, in: [element("AXPopUpButton", "上海"), element("AXStaticText", "上海"), element("AXMenuItem", "上海", 0, 0, .openMenu)]), .one(2))
        XCTAssertEqual(find("上海", .option, in: [element("AXButton", "上海"), element("AXMenuItem", "上海", 0, 0, .openMenu)]), .one(1))
        // 没名字的输入框按旁边的字认：先右边，再下面；有自己名字的不抢。
        let form = [element("AXStaticText", "姓名：*"), element("AXTextField", nil, 100, 0), element("AXTextField", nil, 0, 25),
                    element("AXStaticText", "备注", 0, 60), element("AXTextArea", nil, 0, 85), element("AXTextField", "电话", 100, 60)]
        XCTAssertEqual(find("姓名", .field, in: form), .one(1))
        XCTAssertEqual(find("备注", .field, in: form), .one(4))
        XCTAssertEqual(find("地址", .field, in: form), .none)
        XCTAssertEqual(find("同意", .toggle, in: [element("AXStaticText", "同意", 90, 0), element("AXCheckBox", nil, 0, 0)]), .one(1))
    }

    func testReturnInWebForms() {
        func button(_ names: [String], password: Bool = false) -> String? { GuideActionPolicy.submitButton(among: names, hasPassword: password) }
        XCTAssertEqual(button(["取消", "提交订单"]), "提交订单")
        XCTAssertEqual(button(["Cancel", "Send message"]), "Send message")
        for names in [["Sign in"], ["Search"], ["Delete", "移到废纸篓"], ["Sender"], []] { XCTAssertNil(button(names), "\(names)") }
        // 登录框不问，带卡号密码的付款照样问。
        XCTAssertNil(button(["Submit"], password: true))
        XCTAssertEqual(button(["Submit"]), "Submit")
        XCTAssertEqual(button(["Submit", "Pay now"], password: true), "Pay now")
        for name in ["Search issues", "搜索商品", "Filter"] { XCTAssertTrue(GuideActionPolicy.isSearch(name), name) }
        XCTAssertFalse(GuideActionPolicy.isSearch("姓名"))
    }

    func testHoldAndDragArguments() throws {
        XCTAssertEqual(try ClickArguments(["element": "s1e2", "hold": 1.5]).hold, 1.5)
        XCTAssertNil(try ClickArguments(["element": "s1e2"]).hold)
        for bad in [["hold": 0], ["hold": 11], ["hold": 1, "double": true], ["hold": 1, "button": "right"]] as [[String: Any]] {
            XCTAssertThrowsError(try ClickArguments(bad.merging(["element": "s1e2"]) { a, _ in a }))
        }
        let drag = try DragArguments(["element": "s1e2", "to_x": 10, "to_y": 20])
        XCTAssertEqual(drag.from, .element(GuideElementID(snapshot: 1, index: 2)))
        XCTAssertEqual(drag.to, .spot(CGPoint(x: 10, y: 20)))
        XCTAssertEqual(drag.seconds, 0.5)
        XCTAssertEqual(try DragArguments(["window": 7, "x": 1, "y": 2, "to_element": "s1e3"]).to, .element(GuideElementID(snapshot: 1, index: 3)))
        for bad in [["element": "s1e2"], ["element": "s1e2", "to_x": 1], ["to_x": 1, "to_y": 1], ["element": "s1e2", "to_element": "x"],
                    ["element": "s1e2", "to_x": 1, "to_y": 1, "seconds": 9]] as [[String: Any]] {
            XCTAssertThrowsError(try DragArguments(bad), "\(bad)")
        }
    }

    func testSliderKnob() {
        let wide = CGRect(x: 100, y: 50, width: 220, height: 20), tall = CGRect(x: 0, y: 0, width: 20, height: 220)
        XCTAssertEqual(GuideSlider.knob(in: wide, value: 0, min: 0, max: 100), CGPoint(x: 110, y: 60))
        XCTAssertEqual(GuideSlider.knob(in: wide, value: 100, min: 0, max: 100), CGPoint(x: 310, y: 60))
        XCTAssertEqual(GuideSlider.knob(in: tall, value: 100, min: 0, max: 100), CGPoint(x: 10, y: 10))
        XCTAssertNil(GuideSlider.knob(in: wide, value: 1, min: 5, max: 5))
        // 有的网页报的数值会超出自己的范围：把手还在轨道上。
        XCTAssertEqual(GuideSlider.knob(in: wide, value: 130, min: 0, max: 100), CGPoint(x: 310, y: 60))
        XCTAssertEqual(GuideSlider.knob(in: wide, value: -5, min: 0, max: 100), CGPoint(x: 110, y: 60))
    }

    /// 访达列表的一行：正中间是空白，得抓住文件名。
    func testRowGrip() {
        let row = CGRect(x: 100, y: 40, width: 760, height: 20)
        let icon = CGRect(x: 120, y: 42, width: 16, height: 16), name = CGRect(x: 140, y: 41, width: 88, height: 18), date = CGRect(x: 500, y: 41, width: 120, height: 18)
        XCTAssertEqual(GuideGrip.point(in: row, texts: [name, date], images: [icon]), CGPoint(x: 152, y: 50))
        // 很短的字取它的中间。
        XCTAssertEqual(GuideGrip.point(in: row, texts: [CGRect(x: 140, y: 41, width: 8, height: 18)], images: []), CGPoint(x: 144, y: 50))
        XCTAssertEqual(GuideGrip.point(in: row, texts: [], images: [icon]), CGPoint(x: 128, y: 50))
        // 横着滚过去了，名字不在外面：抓露着的那段。
        XCTAssertEqual(GuideGrip.point(in: CGRect(x: 300, y: 40, width: 400, height: 20), texts: [name, date], images: [icon]), CGPoint(x: 512, y: 50))
        // 列表最下面的一行只露出一截：抓在露着的那截上。
        XCTAssertEqual(GuideGrip.point(in: CGRect(x: 100, y: 40, width: 760, height: 9), texts: [name], images: [icon]), CGPoint(x: 152, y: 45))
        // 名字的开头滚出去了：图标还在就抓图标，不然抓名字露着的那段。
        let cut = CGRect(x: 180, y: 40, width: 100, height: 20)
        XCTAssertEqual(GuideGrip.point(in: cut, texts: [name], images: [CGRect(x: 250, y: 42, width: 16, height: 16)]), CGPoint(x: 258, y: 50))
        XCTAssertEqual(GuideGrip.point(in: cut, texts: [name], images: []), CGPoint(x: 192, y: 50))
        XCTAssertNil(GuideGrip.point(in: row, texts: [], images: []))
        XCTAssertNil(GuideGrip.point(in: row, texts: [CGRect(x: 0, y: 0, width: 50, height: 18)], images: []))
    }

    func testWhatIsSelected() throws {
        func key(_ text: String) throws -> GuideKey { try GuideKey(parsing: text) }
        XCTAssertTrue(try key("cmd+delete").actsOnSelection)
        XCTAssertTrue(try key("opt+cmd+delete").actsOnSelection)
        // 访达的 ⇧⌘⌫ 是清倒废纸篓：照样每次问，但写上选中的是谁，用户会以为只删那一个。
        for other in ["shift+cmd+delete", "opt+shift+cmd+delete", "ctrl+cmd+delete"] {
            XCTAssertFalse(try key(other).actsOnSelection, other)
            XCTAssertEqual(GuideActionPolicy.press(try key(other), inPassword: false, bundleID: "com.apple.finder"), .confirm, other)
        }
        XCTAssertFalse(try key("delete").actsOnSelection)
        XCTAssertFalse(try key("cmd+d").actsOnSelection)

        func chosen(_ names: [String?], count: Int? = nil, at places: [String] = ["0,0"]) -> GuideSelection {
            GuideSelection(kind: .all, names: names, count: count ?? names.count, places: places)
        }
        let one = chosen(["资料01.txt"])
        XCTAssertNil(one.refusal([try key("cmd+delete")]))
        // 夹在一串键里：弹窗里写的不是真正会删的那个。
        XCTAssertTrue(try XCTUnwrap(one.refusal([key("down"), key("cmd+delete")])).contains("on its own"))
        // 什么都没选：不用问用户。⌥⌘⌫ 在表格软件里是删行，不拦。
        XCTAssertTrue(try XCTUnwrap(chosen([]).refusal([key("cmd+delete")])).contains("Nothing is selected"))
        XCTAssertNil(chosen([]).refusal([try key("opt+cmd+delete")]))

        XCTAssertEqual(chosen(["a", "b", "c"], count: 4).shown, ["a", "b", "c"])
        // 有一个读不出名字：一个都不写，不然像是只有写出来的那两个。
        XCTAssertEqual(chosen(["a", nil, "c"]).shown, [])

        // 许可认的是哪几项：名字不同、名字一样的另一个文件、多选了一项，都得重新问。
        for other in [chosen(["资料02.txt"]), chosen(["资料01.txt"], at: ["0,20"]), chosen(["资料01.txt"], count: 2), chosen([nil])] {
            XCTAssertNotEqual(one, other)
            XCTAssertNotEqual(one.key, other.key)
        }
        XCTAssertNotEqual(chosen(["a b"]).key, chosen(["a", "b"], count: 1).key)

        // 菜单里只有这几项管的是选中的东西。清倒废纸篓、删除信箱后面写上「选中的是「资料01.txt」」，用户会以为只删这一个。
        for name in ["移到废纸篓", "删除", "删除…", "立即删除…", "Move to Trash", "Delete", "Delete Immediately…"] {
            XCTAssertTrue(GuideActionPolicy.actsOnSelection(menuItem: name), name)
            XCTAssertEqual(GuideActionPolicy.click(name: name, role: "AXMenuItem"), .confirm, name)
        }
        for name in ["清倒废纸篓…", "删除信箱…", "抹掉已删除邮件", "Empty Trash…", "Delete Mailbox…", "Erase Deleted Items", "发送", "复制", ""] {
            XCTAssertFalse(GuideActionPolicy.actsOnSelection(menuItem: name), name)
        }

        // 太长的从中间省略：区别在末尾的两个文件不能看着一样。
        let long = String(repeating: "很长的名字", count: 12)
        XCTAssertEqual(GuideSelection.short(long + "1.pdf").count, 50)
        XCTAssertNotEqual(GuideSelection.short(long + "1.pdf"), GuideSelection.short(long + "2.pdf"))
        XCTAssertEqual(GuideSelection.short("资料01.txt"), "资料01.txt")
    }

    /// 子菜单里的一项连着前面几层一起看。
    func testSubmenuNames() {
        for name in ["删除 ▸ 行", "Delete ▸ Rows"] { XCTAssertEqual(GuideActionPolicy.click(name: name, role: "AXMenuItem"), .confirm, name) }
        for name in ["行", "Rows", "移到 ▸ 工作"] { XCTAssertEqual(GuideActionPolicy.click(name: name, role: "AXMenuItem"), .allowed, name) }
    }

    /// 用户点「允许」会让菜单收起。照原样重新打开，许可还在；点了别的就作废。
    func testReopeningTheMenu() {
        func isKept(_ clicks: [String], _ approved: [String]) -> Bool { GuideActionPolicy.isReopening(clicks, approved: approved) }
        XCTAssertTrue(isKept(["更多"], ["更多"]))
        // 子菜单要点两下，头一下不能就作废了。
        XCTAssertTrue(isKept(["右键 行甲"], ["右键 行甲", "移到 ▸"]))
        XCTAssertTrue(isKept(["右键 行甲", "移到 ▸"], ["右键 行甲", "移到 ▸"]))
        // 「下一条」「行乙」之后再打开同一个「更多」，管的就是另一条了。
        for other in ["下一条", "行乙", "右键 行乙"] { XCTAssertFalse(isKept([other], ["更多"]), other) }
        XCTAssertFalse(isKept(["右键 行甲", "复制到 ▸"], ["右键 行甲", "移到 ▸"]))
        XCTAssertFalse(isKept(["更多", "移到 ▸"], ["更多"]))
        // 做的不是点击，或者许可不是菜单里那一项的。
        XCTAssertFalse(isKept([], ["更多"]))
        XCTAssertFalse(isKept(["更多"], []))
        XCTAssertFalse(isKept([], []))
    }

    /// 「允许这一次」什么时候还算数：两分钟内、同一条打开菜单的路、用户答完没在这个 App 里动过手。
    func testAnApprovalInHand() {
        let at = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let approval = GuideApproval(client: "a", pid: 7, path: ["更多"], at: at)
        func isValid(_ path: [String]? = ["更多"], press: TimeInterval? = nil, after: TimeInterval = 60) -> Bool {
            approval.isValid(path: path, lastPress: press.map(at.addingTimeInterval), now: at.addingTimeInterval(after))
        }
        XCTAssertTrue(isValid())
        XCTAssertTrue(isValid(after: 119))
        XCTAssertFalse(isValid(after: 120))
        // 答之前按的不算，答之后按的才算。
        XCTAssertTrue(isValid(press: -5))
        XCTAssertFalse(isValid(press: 0.5))
        // 换了别的菜单、不是我们点开的菜单。
        XCTAssertFalse(isValid(["文件"]))
        XCTAssertFalse(isValid([]))
        XCTAssertFalse(isValid(nil))
        XCTAssertFalse(GuideApproval(client: "a", pid: 7, path: [], at: at).isValid(path: nil, lastPress: nil, now: at))

        // 又做成了一个动作。
        XCTAssertTrue(approval.survives(clicks: ["更多"], client: "a", pid: 7))
        XCTAssertFalse(approval.survives(clicks: ["下一条"], client: "a", pid: 7))
        XCTAssertFalse(approval.survives(clicks: [], client: "a", pid: 7))
        // 自己去别的 App 里做了事，或者别的 AI 动了同一个 App：作废。别的 AI 在别的 App 里做的不相干。
        XCTAssertFalse(approval.survives(clicks: ["下一条"], client: "a", pid: 8))
        XCTAssertFalse(approval.survives(clicks: ["下一条"], client: "b", pid: 7))
        XCTAssertTrue(approval.survives(clicks: ["下一条"], client: "b", pid: 8))
    }

    /// 数和符号自己会变，只比字；字变了就是换了地方。
    func testWindowTitleThatKeepsChanging() {
        for (a, b) in [("收件箱 – 12 封未读", "收件箱 – 1,011 封未读"), ("收件箱 – 12 封邮件，3 封未读", "收件箱 – 13 封邮件，4 封未读"), ("微信 (3)", "微信"),
                       ("专注 24:59", "专注 24:58"), ("⠋ 编译", "⠙ 编译"), ("● 草稿", "草稿"), ("Inbox – 2 unread", "Inbox – 12 unread")] {
            XCTAssertEqual(GuideText.steadyTitle(a), GuideText.steadyTitle(b))
        }
        for (a, b) in [("收件箱 – 12 封未读", "草稿 – 12 封未读"), ("收件箱 – 谷歌", "收件箱 – 苹果"), ("Inbox", "Outbox"), ("资料", "资料 – 已锁定"), ("下载", "")] {
            XCTAssertNotEqual(GuideText.steadyTitle(a), GuideText.steadyTitle(b), a)
        }
    }

    /// 右键点文件只会弹出菜单，文件名里有「付款」也不用问；按钮、菜单项用右键也可能触发。
    func testRightClickOnAFile() {
        for role in ["AXRow", "AXCell", "AXGroup", "AXImage", "AXStaticText"] {
            XCTAssertEqual(GuideActionPolicy.click(name: "付款单.pdf", role: role, right: true), .allowed, role)
            XCTAssertEqual(GuideActionPolicy.click(name: "付款单.pdf", role: role), .confirm, role)
        }
        for role in ["AXButton", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXLink", ""] {
            XCTAssertEqual(GuideActionPolicy.click(name: "付款", role: role, right: true), .confirm, role)
        }
    }

    func testRowMerge() {
        func part(_ role: String, _ name: String?, _ value: String? = nil) -> GuideElement { GuideElement(role: role, name: name, value: value, frameCG: .zero) }
        func merge(_ parts: [GuideElement], selected: Bool = false) -> [String?]? { GuideRow.merge(parts, selected: selected).map { [$0.name, $0.value] } }
        let date = part("AXStaticText", "今天 13:30"), size = part("AXStaticText", "4 KB")
        XCTAssertEqual(merge([part("AXStaticText", "张三"), date, size]), ["张三", "今天 13:30 · 4 KB"])
        XCTAssertEqual(merge([part("AXStaticText", "收件箱")]), ["收件箱", nil])
        XCTAssertEqual(merge([part("AXTextField", nil, "测试文件A.txt"), date], selected: true), ["测试文件A.txt", "selected · 今天 13:30"])
        // 文件夹那行多一个展开用的小三角，在名字前面或后面。
        let triangle = part("AXDisclosureTriangle", nil), folder = part("AXTextField", nil, "目标文件夹")
        XCTAssertEqual(merge([folder, triangle, date]), ["目标文件夹", "今天 13:30"])
        XCTAssertEqual(merge([triangle, folder, date]), ["目标文件夹", "今天 13:30"])
        // 有别的控件的不合：合了就点不到它。
        for other in ["AXButton", "AXCheckBox", "AXTextField", "AXRow"] { XCTAssertNil(merge([part("AXStaticText", "a"), part(other, "b")]), other) }
        XCTAssertNil(merge([part("AXButton", "b"), date]))
        XCTAssertNil(merge([triangle]))
        XCTAssertNil(merge([]))
    }

    func testWhatACoordinateClickHits() {
        for role in ["AXStaticText", "AXLink", "AXImage"] { XCTAssertTrue(GuideActionPolicy.isPressable(name: "删除", role: role), role) }
        XCTAssertFalse(GuideActionPolicy.isPressable(name: "Please send us a note if anything looks wrong", role: "AXStaticText"))
        XCTAssertFalse(GuideActionPolicy.isPressable(name: "Post by someone", role: "AXGroup"))
    }
}
