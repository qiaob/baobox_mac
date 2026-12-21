import AppKit
import ApplicationServices

/// 读一个 App 窗口里有哪些元素（docs/ai-guide/DESIGN.md §2 `look`）。**后台线程调用**：AX 调用会阻塞。
/// 只读，不碰任何会触发动作的 AX 接口。
enum WindowReader {
    static let maxElements = 300
    static let maxOffscreen = 80
    static let maxNodes = 6000
    static let scanTime: TimeInterval = 1.5
    static let menuTime: TimeInterval = 0.6
    static let maxMenuItems = 600

    /// 屏幕上的一扇窗（CGWindowList，前到后）。
    struct ScreenWindow {
        let id: Int
        let pid: pid_t
        let layer: Int
        let frame: CGRect
    }

    /// 读到的元素和它的 AX 句柄。
    struct Item {
        let element: GuideElement
        let handle: AXUIElement
        /// 能看见它的范围，相对窗口左上角（滚动区会再裁一刀）；菜单里的不裁，为 nil。
        let clip: CGRect?
    }

    struct Scan {
        let window: ScreenWindow
        let title: String?
        let items: [Item]
        let menus: [GuideMenuPath]
        let truncated: Bool
        let hasSecureField: Bool
        let otherWindows: [(id: Int, title: String?)]
    }

    enum Failure: Error {
        /// 当前桌面上没有这个 App 的窗口。
        case noWindow
        /// 有窗口，但辅助功能读不到。
        case unreadable
    }

    // MARK: - 窗口

    /// 屏幕上此刻的窗口，前到后；看不见的、太小的不要。
    static func screenWindows() -> [ScreenWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? Int, let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = info[kCGWindowLayer as String] as? Int, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width > 1, frame.height > 1 else { return nil }
            return ScreenWindow(id: id, pid: pid, layer: layer, frame: frame)
        }
    }

    /// 这个 App 能读的窗口（普通层级、不太小），前到后，配上 AX 句柄。
    private static func readableWindows(pid: pid_t, app: AXUIElement) -> [(window: ScreenWindow, handle: AXUIElement)] {
        var handles = elements(copy(app, kAXWindowsAttribute))
        // 有的 App（Brave）窗口列表是空的，但焦点窗口 / 主窗口读得到（2026-12-21 探针）。
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let handle = element(copy(app, name)), !handles.contains(where: { CFEqual($0, handle) }) { handles.append(handle) }
        }
        let framed = handles.compactMap { handle in frame(of: handle).map { (handle, $0) } }
        return screenWindows().filter { $0.pid == pid && $0.layer == 0 && $0.frame.width >= 100 && $0.frame.height >= 60 }
            .compactMap { window in
                framed.first { nearlyEqual($0.1, window.frame) }.map { (window, $0.0) }
            }
    }

    private static func nearlyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    /// 窗口标题（没有读标题的权限 / 没标题为 nil）。
    static func titles(pid: pid_t) -> [(id: Int, title: String?)] {
        let app = application(pid)
        return readableWindows(pid: pid, app: app).map { ($0.window.id, string(copy($0.handle, kAXTitleAttribute))) }
    }

    // MARK: - 扫描

    /// `windowID` 为 nil = 最前面的窗口。
    static func scan(pid: pid_t, windowID: Int?) throws -> Scan {
        let app = application(pid)
        let windows = readableWindows(pid: pid, app: app)
        guard let chosen = windowID.map({ id in windows.first { $0.window.id == id } }) ?? windows.first else {
            let onScreen = screenWindows().contains { $0.pid == pid && $0.layer == 0 && (windowID == nil || $0.id == windowID) }
            throw onScreen ? Failure.unreadable : Failure.noWindow
        }
        var walker = Walker(window: chosen.window.frame)
        walker.walk(chosen.handle)
        // Electron 类 App 可能要先打开这个开关才给网页内容；只在几乎什么都没读到时试一次，开了就留着（关掉元素句柄会失效）。
        if walker.webAreas == 0, walker.items.count < 10,
           AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
            Thread.sleep(forTimeInterval: 1)
            var second = Walker(window: chosen.window.frame)
            second.walk(chosen.handle)
            if second.items.count > walker.items.count { walker = second }
        }
        // 右键菜单这类直接挂在 App 下面的展开菜单。
        for child in elements(copy(app, kAXChildrenAttribute)) where string(copy(child, kAXRoleAttribute)) == "AXMenu" {
            walker.walk(child, inMenu: true)
        }
        let menus = scanMenuBar(app, into: &walker)
        return Scan(window: chosen.window, title: string(copy(chosen.handle, kAXTitleAttribute)), items: walker.items, menus: menus,
                    truncated: walker.truncated, hasSecureField: walker.hasSecureField,
                    otherWindows: windows.filter { $0.window.id != chosen.window.id }
                        .map { ($0.window.id, string(copy($0.handle, kAXTitleAttribute))) })
    }

    private struct Walker {
        let window: CGRect
        let deadline = Date().addingTimeInterval(WindowReader.scanTime)
        var items: [Item] = []
        var nodes = 0
        var offscreen = 0
        var webAreas = 0
        var truncated = false
        var hasSecureField = false

        init(window: CGRect) { self.window = window }

        mutating func walk(_ root: AXUIElement, inMenu: Bool = false) {
            _ = visit(root, depth: 0, clip: window, inMenu: inMenu, insideControl: false)
        }

        /// 返回子树里的文字，给没有名字的按钮当名字。
        private mutating func visit(_ handle: AXUIElement, depth: Int, clip: CGRect, inMenu: Bool, insideControl: Bool) -> [String] {
            guard depth <= 60 else { return [] }
            guard nodes < WindowReader.maxNodes, items.count < WindowReader.maxElements, Date() < deadline else {
                truncated = true
                return []
            }
            guard let node = Node(handle) else { return [] }
            nodes += 1
            if node.role == "AXWebArea" { webAreas += 1 }
            if node.secure { hasSecureField = true }
            let inMenu = inMenu || node.role == "AXMenu"
            // 滚动区把里面的东西裁到自己的范围；网页区域的矩形是整个页面，不能拿来裁。
            var clip = clip
            if node.role == "AXScrollArea", let frame = node.frame { clip = clip.intersection(frame) }

            let isText = node.role == "AXStaticText"
            let isControl = WindowReader.controlRoles.contains(node.role)
                || (WindowReader.maybeControlRoles.contains(node.role) && node.name != nil && WindowReader.canPress(handle))
            // 先占住位置，保证父在前子在后（名字可能要等子树走完才知道）。
            let slot = items.count
            var texts: [String] = []
            for child in node.children {
                let found = visit(child, depth: depth + 1, clip: clip, inMenu: inMenu, insideControl: insideControl || isControl)
                if texts.count < 4 { texts += found }
            }
            if isText {
                let text = node.name ?? node.value
                if !insideControl, let text { add(node, handle, name: text, value: nil, clip: clip, inMenu: inMenu, at: slot) }
                return text.map { [$0] } ?? []
            }
            if isControl {
                let name = node.name ?? (texts.isEmpty ? nil : texts.joined(separator: " "))
                add(node, handle, name: name, value: node.value, clip: clip, inMenu: inMenu, at: slot)
            }
            return node.name.map { [$0] } ?? texts
        }

        private mutating func add(_ node: Node, _ handle: AXUIElement, name: String?, value: String?, clip: CGRect, inMenu: Bool, at slot: Int) {
            guard let frame = node.frame, frame.width > 1, frame.height > 1 else { return }
            if inMenu, node.role == "AXMenuItem", name == nil { return } // 分隔线
            let visible = inMenu || clip.contains(CGPoint(x: frame.midX, y: frame.midY))
            if !visible {
                offscreen += 1
                if offscreen > WindowReader.maxOffscreen { truncated = true; return }
            }
            let place: GuideElement.Place = inMenu ? .openMenu : (visible ? .window : .offscreen)
            let element = GuideElement(role: node.role, name: name, value: node.secure ? nil : value, frameCG: frame, place: place,
                                       enabled: node.enabled, secure: node.secure)
            items.insert(Item(element: element, handle: handle, clip: inMenu ? nil : clip.offsetBy(dx: -window.minX, dy: -window.minY)),
                         at: min(slot, items.count))
        }
    }

    // MARK: - 菜单栏

    /// 菜单栏每一项都给编号；展开着的菜单给里面的项编号，没展开的只给路径。
    private static func scanMenuBar(_ app: AXUIElement, into walker: inout Walker) -> [GuideMenuPath] {
        guard let bar = element(copy(app, kAXMenuBarAttribute)) else { return [] }
        let deadline = Date().addingTimeInterval(menuTime)
        var paths: [GuideMenuPath] = []
        var items: [Item] = []

        func visit(_ menu: AXUIElement, path: [String], open: Bool) {
            for handle in elements(copy(menu, kAXChildrenAttribute)) {
                guard Date() < deadline, paths.count < maxMenuItems else { return }
                guard let node = Node(handle), let name = node.name else { continue }
                let submenu = node.children.first
                if open, let frame = node.frame, frame.width > 1, frame.height > 1 {
                    items.append(Item(element: GuideElement(role: node.role, name: name, value: nil, frameCG: frame, place: .openMenu, enabled: node.enabled),
                                      handle: handle, clip: nil))
                    if let submenu { visit(submenu, path: path + [name], open: node.selected) }
                } else if let submenu, path.count < 3 {
                    visit(submenu, path: path + [name], open: false)
                } else {
                    paths.append(GuideMenuPath(path: path + [name], enabled: node.enabled))
                }
            }
        }
        // 第一项是苹果菜单，和 App 无关。
        for handle in elements(copy(bar, kAXChildrenAttribute)).dropFirst() {
            guard let node = Node(handle), let name = node.name, let frame = node.frame, frame.width > 1 else { continue }
            items.append(Item(element: GuideElement(role: node.role, name: name, value: nil, frameCG: frame, place: .menuBar), handle: handle, clip: nil))
            if let menu = node.children.first { visit(menu, path: [name], open: node.selected) }
        }
        walker.items = items + walker.items
        return paths
    }

    // MARK: - AX 读取

    private static let controlRoles: Set<String> = [
        "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXTabButton",
        "AXTextField", "AXTextArea", "AXComboBox", "AXDisclosureTriangle", "AXStepper", "AXSlider", "AXSwitch", "AXIncrementor",
        "AXSegmentedControl", "AXColorWell",
    ]
    /// 有名字、又能按的才算控件（问一次 AXPress）。
    private static let maybeControlRoles: Set<String> = ["AXGroup", "AXImage", "AXCell", "AXRow"]

    private static let nodeAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXPositionAttribute,
        kAXSizeAttribute, kAXChildrenAttribute, kAXValueAttribute, kAXEnabledAttribute, kAXSelectedAttribute, kAXPlaceholderValueAttribute,
    ] as CFArray

    /// 一次取回一个元素要用的全部属性（比逐个取快得多）。
    private struct Node {
        let role: String
        let name: String?
        let value: String?
        let frame: CGRect?
        let children: [AXUIElement]
        let enabled: Bool
        let selected: Bool
        let secure: Bool

        init?(_ handle: AXUIElement) {
            var ref: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(handle, WindowReader.nodeAttributes, AXCopyMultipleAttributeOptions(), &ref) == .success,
                  let values = ref as? [AnyObject], values.count == 12 else { return nil }
            func text(_ index: Int) -> String? {
                guard let text = values[index] as? String else { return nil }
                // 先截短再清理：文本框的值可能是整篇文章。
                let cleaned = GuideText.oneLine(String(text.prefix(400)), limit: GuideText.maxValueLength)
                return cleaned.isEmpty ? nil : cleaned
            }
            role = values[0] as? String ?? ""
            secure = (values[1] as? String) == (kAXSecureTextFieldSubrole as String)
            let isField = role == "AXTextField" || role == "AXTextArea" || role == "AXComboBox"
            name = text(2) ?? text(3) ?? (isField ? text(11) : nil) ?? text(4)
            children = values[7] as? [AXUIElement] ?? []
            enabled = values[9] as? Bool ?? true
            selected = values[10] as? Bool ?? false
            switch role {
            case "AXCheckBox", "AXSwitch", "AXRadioButton":
                value = (values[8] as? NSNumber).map { $0.intValue == 1 ? "on" : ($0.intValue == 0 ? "off" : "mixed") }
            default:
                value = secure ? nil : text(8)
            }
            frame = WindowReader.rect(position: values[5], size: values[6])
        }
    }

    private static func canPress(_ handle: AXUIElement) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyActionNames(handle, &names) == .success, let list = names as? [String] else { return false }
        return list.contains(kAXPressAction)
    }

    static func application(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return app
    }

    /// 元素此刻的矩形（CG 全局坐标）；读不到 = 没了，或者 App 没回话。
    static func frame(of handle: AXUIElement) -> CGRect? {
        guard let position = copy(handle, kAXPositionAttribute), let size = copy(handle, kAXSizeAttribute) else { return nil }
        return rect(position: position, size: size)
    }

    private static func rect(position: CFTypeRef, size: CFTypeRef) -> CGRect? {
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent),
              origin.x.isFinite, origin.y.isFinite, extent.width.isFinite, extent.height.isFinite else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    private static func copy(_ handle: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var ref: CFTypeRef?
        return AXUIElementCopyAttributeValue(handle, attribute as CFString, &ref) == .success ? ref : nil
    }

    private static func string(_ ref: CFTypeRef?) -> String? {
        guard let text = ref as? String else { return nil }
        let cleaned = GuideText.oneLine(text, limit: GuideText.maxValueLength)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func element(_ ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private static func elements(_ ref: CFTypeRef?) -> [AXUIElement] { ref as? [AXUIElement] ?? [] }
}
