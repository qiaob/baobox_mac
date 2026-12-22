import XCTest

final class AIGuideLogicTests: XCTestCase {
    private let window = CGRect(x: 100, y: 50, width: 800, height: 600)

    func testElementIDRoundTripAndRejectsJunk() {
        XCTAssertEqual(GuideElementID("s3e12"), GuideElementID(snapshot: 3, index: 12))
        XCTAssertEqual(GuideElementID(" S3E12 ")?.text, "s3e12")
        for bad in ["", "s3", "e12", "3e12", "s0e1", "s1e0", "s-1e2", "sxe1"] { XCTAssertNil(GuideElementID(bad), bad) }
    }

    func testListUsesWindowCoordinatesAndHidesPasswords() {
        let elements = [
            GuideElement(role: "AXButton", name: "Share\n\"x\"", value: nil, frameCG: CGRect(x: 140, y: 60, width: 40, height: 28)),
            GuideElement(role: "AXTextField", name: "Password", value: "hunter2", frameCG: CGRect(x: 100, y: 50, width: 9, height: 9), secure: true),
            GuideElement(role: "AXButton", name: nil, value: nil, frameCG: .zero, place: .offscreen, enabled: false),
        ]
        let text = GuideText.list(.init(id: 7, app: "Notes", bundleID: "com.apple.Notes", windowID: 18, windowTitle: "T", windowFrame: window,
                                        elements: elements, menus: [GuideMenuPath(path: ["File", "Export"], enabled: true)]))
        XCTAssertTrue(text.contains("s7e1 button \"Share 'x'\" at 40,10 40x28"), text)
        XCTAssertFalse(text.contains("hunter2"))
        XCTAssertTrue(text.contains("s7e3 button unnamed offscreen (scroll to it) disabled"), text)
        // 没展开的菜单项只有搜到才列（里面有历史记录、书签）。
        XCTAssertTrue(text.contains("(1 closed menu items are not listed") && !text.contains("File > Export"), text)
    }

    func testQueryKeepsOriginalNumbers() {
        let elements = ["Open", "Save", "Save As"].map { GuideElement(role: "AXButton", name: $0, value: nil, frameCG: window) }
        var snapshot = GuideText.Snapshot(id: 1, app: "A", bundleID: "a", windowID: 1, windowTitle: nil, windowFrame: window, elements: elements, menus: [])
        snapshot.query = "save"
        let text = GuideText.list(snapshot)
        XCTAssertFalse(text.contains("s1e1 "))
        XCTAssertTrue(text.contains("s1e2 button \"Save\""))
        XCTAssertTrue(text.contains("s1e3 "))
        snapshot.menus = [GuideMenuPath(path: ["File", "Save"], enabled: true), GuideMenuPath(path: ["File", "Export"], enabled: true)]
        XCTAssertTrue(GuideText.list(snapshot).contains("File > Save") && !GuideText.list(snapshot).contains("File > Export"))
        snapshot.query = "zzz"
        XCTAssertTrue(GuideText.list(snapshot).contains("No element matches \"zzz\""))
    }

    func testOneLineStripsControlAndBidiButKeepsEmoji() {
        XCTAssertEqual(GuideText.oneLine("a\u{202E}b\r\n\tc", limit: 20), "a b c")
        XCTAssertEqual(GuideText.oneLine("👩‍💻 ok", limit: 20), "👩‍💻 ok")
        XCTAssertEqual(GuideText.oneLine("abcdef", limit: 4), "abc…")
    }

    func testPointArguments() throws {
        let element = try PointArguments(["element": "s1e2", "text": "点这里"])
        XCTAssertEqual(element.target, .element(GuideElementID(snapshot: 1, index: 2)))
        XCTAssertTrue(element.wait)
        let area = try PointArguments(["window": 5_000_000, "x": "10", "y": 20.5, "width": 30, "height": 40, "text": "t", "wait": false, "step": 200])
        XCTAssertEqual(area.target, .area(window: 5_000_000, rect: CGRect(x: 10, y: 20.5, width: 30, height: 40)))
        XCTAssertFalse(area.wait)
        XCTAssertNil(area.step)
        XCTAssertThrowsError(try PointArguments(["text": "t"]))
        XCTAssertThrowsError(try PointArguments(["element": "s1e2", "text": " \n "]))
        XCTAssertThrowsError(try PointArguments(["window": 5, "x": 1, "y": 1, "width": 0, "height": 9, "text": "t"]))
        XCTAssertThrowsError(try PointArguments(["window": 5, "x": "nan", "y": 1, "width": 9, "height": 9, "text": "t"]))
        XCTAssertLessThanOrEqual(try PointArguments(["element": "s1e2", "text": String(repeating: "长", count: 500)]).text.count, PointArguments.maxText)
    }

    func testGrants() {
        var grants = GuideGrants()
        XCTAssertEqual(grants.decision(client: "codex", bundleID: "a"), .ask)
        grants.record(.hour, client: "codex", bundleID: "a", appName: "A")
        XCTAssertEqual(grants.decision(client: "codex", bundleID: "a"), .allowed)
        XCTAssertEqual(grants.decision(client: "cursor", bundleID: "a"), .ask)
        XCTAssertTrue(grants.saved.isEmpty)
        // 到点失效，要重新问。
        let start = Date()
        grants.record(.hour, client: "codex", bundleID: "a", appName: "A", now: start)
        XCTAssertEqual(grants.decision(client: "codex", bundleID: "a", now: start.addingTimeInterval(3599)), .allowed)
        XCTAssertEqual(grants.decision(client: "codex", bundleID: "a", now: start.addingTimeInterval(3600)), .ask)
        grants.record(.never, client: "codex", bundleID: "a", appName: "A")
        XCTAssertEqual(grants.decision(client: "codex", bundleID: "a"), .denied)
        XCTAssertEqual(GuideGrants(saved: grants.saved).decision(client: "codex", bundleID: "a"), .denied)
        grants.remove(id: grants.saved[0].id)
        XCTAssertEqual(grants.decision(client: "codex", bundleID: "a"), .ask)
        grants.record(.hour, client: "codex", bundleID: "b", appName: "B")
        grants.record(.always, client: "codex", bundleID: "c", appName: "C")
        grants.record(.always, client: "cursor", bundleID: "c", appName: "C")
        grants.removeAll(client: "codex")
        XCTAssertEqual(grants.decision(client: "codex", bundleID: "b"), .ask)
        XCTAssertEqual(grants.decision(client: "codex", bundleID: "c"), .ask)
        XCTAssertEqual(grants.decision(client: "cursor", bundleID: "c"), .allowed)
    }

    func testBubbleNeverCoversTargetWhenThereIsRoom() {
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 875)
        let size = CGSize(width: 260, height: 90)
        for x in stride(from: screen.minX, through: screen.maxX - 60, by: 60) {
            for y in stride(from: screen.minY, through: screen.maxY - 24, by: 40) {
                let target = CGRect(x: x, y: y, width: 60, height: 24)
                let bubble = CGRect(origin: GuideGeometry.bubbleOrigin(size: size, target: target, visible: screen), size: size)
                XCTAssertTrue(screen.contains(bubble), "\(target) → \(bubble)")
                XCTAssertFalse(bubble.intersects(GuideGeometry.ringRect(target: target)), "\(target) → \(bubble)")
            }
        }
    }

    func testBubbleStaysOnScreenForHugeTarget() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let origin = GuideGeometry.bubbleOrigin(size: CGSize(width: 260, height: 90), target: screen, visible: screen)
        XCTAssertTrue(screen.contains(CGRect(origin: origin, size: CGSize(width: 260, height: 90))))
    }

    func testImageSizeIsOneToOneUntilTheLimit() {
        XCTAssertEqual(GuideGeometry.imageSize(window: CGSize(width: 1200, height: 800)).pointsPerPixel, 1)
        let big = GuideGeometry.imageSize(window: CGSize(width: 3136, height: 1000))
        XCTAssertEqual(big.pointsPerPixel, 2)
        XCTAssertEqual(big.size, CGSize(width: 1568, height: 500))
    }

    func testTemporaryGrantsAreListedAndDropped() {
        var grants = GuideGrants()
        let start = Date()
        grants.record(.hour, client: "codex", bundleID: "a", appName: "A", now: start)
        XCTAssertEqual(grants.temporary.map(\.entry.appName), ["A"])
        grants.dropTemporary(now: start.addingTimeInterval(10))
        XCTAssertEqual(grants.temporary.count, 1)
        grants.dropTemporary(now: start.addingTimeInterval(3600))
        XCTAssertTrue(grants.temporary.isEmpty)
        grants.record(.hour, client: "codex", bundleID: "a", appName: "A")
        grants.dropTemporary(all: true)
        XCTAssertEqual(grants.decision(client: "codex", bundleID: "a"), .ask)
    }

    func testVisiblePart() {
        let clip = CGRect(x: 0, y: 0, width: 600, height: 400)
        // 比窗口高得多的文本框：只圈露出来的那段。
        XCTAssertEqual(GuideGeometry.visiblePart(CGRect(x: 0, y: -100, width: 600, height: 7014), in: clip), clip)
        XCTAssertNil(GuideGeometry.visiblePart(CGRect(x: 0, y: 397, width: 100, height: 30), in: clip))
        XCTAssertNil(GuideGeometry.visiblePart(CGRect(x: 0, y: 500, width: 100, height: 30), in: clip))
        XCTAssertEqual(GuideGeometry.visiblePart(CGRect(x: 10, y: 10, width: 4, height: 4), in: clip), CGRect(x: 10, y: 10, width: 4, height: 4))
    }

    func testDockIconsAndHiddenDockEdge() {
        let icon = GuideElement(role: "AXDockItem", name: "Safari", value: nil, frameCG: CGRect(x: 100, y: 898, width: 63, height: 79), place: .dock)
        XCTAssertEqual(GuideText.line(icon, id: GuideElementID(snapshot: 1, index: 2), window: .zero), "s1e2 icon \"Safari\" in the Dock")
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        // 藏在屏幕下面：气泡贴着底边那一点。
        let edge = GuideGeometry.edgeRect(of: CGRect(x: 100, y: 1000, width: 60, height: 80), in: screen)
        XCTAssertEqual(edge, CGRect(x: 130, y: 981, width: 1, height: 1))
    }
}
