import AppKit
import ApplicationServices

/// 读一个 App 窗口里有哪些元素（docs/ai-guide/DESIGN.md §2 `look`）。**后台线程调用**：AX 调用会阻塞。
/// 只读，不碰任何会触发动作的 AX 接口（动手的在 `GuideInput`）。
enum WindowReader {
    static let maxElements = 300
    static let maxOffscreen = 80
    static let maxNodes = 6000
    static let scanTime: TimeInterval = 1.5
    /// 带过滤词时多给点时间：名额不会先用完，要找的可能在后面。
    static let queryScanTime: TimeInterval = 3
    static let maxDepth = 100
    static let menuTime: TimeInterval = 0.6
    static let maxMenuItems = 600

    /// 屏幕上的一扇窗（CGWindowList，前到后）。
    struct ScreenWindow {
        let id: Int
        let pid: pid_t
        let layer: Int
        let frame: CGRect
        /// 没有录屏权限时为 nil。
        let name: String?
    }

    /// 读到的元素和它的 AX 句柄。
    struct Item {
        let element: GuideElement
        let handle: AXUIElement
        /// 能看见它的范围，相对窗口左上角（滚动区会再裁一刀）；菜单里的不裁，为 nil。
        let clip: CGRect?
        var inWeb = false
    }

    struct Scan {
        let window: ScreenWindow
        let title: String?
        let items: [Item]
        let menus: [GuideMenuPath]
        let truncated: Bool
        /// 能不能截图：有密码框、没找完、或分不清是哪扇窗时不给。
        let screenshot: ScreenshotAnswer
        let otherWindows: [(id: Int, title: String?)]
        /// 截图时要放进去的窗：它自己，加上全屏时拆出去的工具栏。
        var pictureWindows: [Int] = []
        /// 长列表里露在外面的才读，没读的有这么多行。
        var hiddenRows = 0
    }

    enum ScreenshotAnswer { case allowed, passwordField, unsure }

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
            return ScreenWindow(id: id, pid: pid, layer: layer, frame: frame,
                                name: (info[kCGWindowName as String] as? String).map { GuideText.oneLine($0, limit: GuideText.maxValueLength) })
        }
    }

    /// 屏幕上的这扇窗；全屏时拆出去的标签栏、工具栏并进来（Brave 是三扇叠着：标签页 40、地址栏 75、网页）。
    static func window(_ id: Int, in windows: [ScreenWindow]) -> ScreenWindow? { joined(id, windows)?.window }

    /// 截图时要放进去的窗：它自己，加上拆出去的那几条。
    /// 只要画面、不列元素时用：哪扇窗、能不能截、要放进去哪几扇。
    static func picture(pid: pid_t, windowID: Int?) -> (window: ScreenWindow, answer: ScreenshotAnswer, pictureWindows: [Int])? {
        let app = application(pid), windows = readableWindows(pid: pid, app: app)
        guard let chosen = windowID.map({ id in windows.first { $0.window.id == id } }) ?? front(windows, app) else { return nil }
        return (chosen.window, chosen.sure ? findSecureField(chosen.handle) : .unsure, pictureWindows(chosen.window.id))
    }

    private static func pictureWindows(_ id: Int) -> [Int] { joined(id, screenWindows())?.ids ?? [id] }

    private static func joined(_ id: Int, _ windows: [ScreenWindow]) -> (window: ScreenWindow, ids: [Int])? {
        guard let main = windows.first(where: { $0.id == id }) else { return nil }
        var frame = main.frame, ids = [id]
        while let strip = windows.first(where: { $0.pid == main.pid && $0.layer == 0 && !ids.contains($0.id) && GuideGeometry.isToolbar($0.frame, of: frame) }) {
            frame = frame.union(strip.frame)
            ids.append(strip.id)
        }
        return (ScreenWindow(id: main.id, pid: main.pid, layer: main.layer, frame: frame, name: main.name), ids)
    }

    /// 这个 App 能读的窗口（普通层级、不太小），前到后，配上 AX 句柄。
    private static func readableWindows(pid: pid_t, app: AXUIElement) -> [(window: ScreenWindow, handle: AXUIElement, sure: Bool)] {
        var handles = elements(copy(app, kAXWindowsAttribute))
        // 有的 App（Brave）窗口列表是空的，但焦点窗口 / 主窗口读得到（2026-12-21 探针）。
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let handle = element(copy(app, name)), !handles.contains(where: { CFEqual($0, handle) }) { handles.append(handle) }
        }
        // 两扇窗口可能一样大、叠在一起（都最大化）：用过的句柄不再用，先按标题认。
        var framed = handles.compactMap { handle in frame(of: handle).map { (handle, $0) } }
        let all = screenWindows().filter { $0.pid == pid && $0.layer == 0 && $0.frame.width >= 100 }
        // 拆出去的工具栏不单独算一扇：它的东西在主窗口里也读得到。
        return all.filter { window in window.frame.height >= 60 && !all.contains { GuideGeometry.isToolbar(window.frame, of: $0.frame) } }
            .compactMap { window in
                let same = framed.indices.filter { nearlyEqual(framed[$0].1, window.frame) }
                guard let first = same.first else { return nil }
                let titled = same.count < 2 ? [] : same.filter { window.name != nil && string(copy(framed[$0].0, kAXTitleAttribute)) == window.name }
                let pick = titled.first ?? first
                return (self.window(window.id, in: all) ?? window, framed.remove(at: pick).0, same.count < 2 || titled.count == 1)
            }
    }

    /// 键盘此刻归哪扇窗：App 自己报的焦点窗口；没报就取最前面的。
    private static func front(_ windows: [(window: ScreenWindow, handle: AXUIElement, sure: Bool)], _ app: AXUIElement)
        -> (window: ScreenWindow, handle: AXUIElement, sure: Bool)? {
        let focused = element(copy(app, kAXFocusedWindowAttribute))
        return windows.first { window in focused.map { CFEqual($0, window.handle) } ?? false } ?? windows.first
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
    static func scan(pid: pid_t, windowID: Int?, query: String = "", screenshot: Bool = false) throws -> Scan {
        let app = application(pid)
        let windows = readableWindows(pid: pid, app: app)
        guard let chosen = windowID.map({ id in windows.first { $0.window.id == id } }) ?? front(windows, app) else {
            let onScreen = screenWindows().contains { $0.pid == pid && $0.layer == 0 && (windowID == nil || $0.id == windowID) }
            throw onScreen ? Failure.unreadable : Failure.noWindow
        }
        // 展开着的菜单先读，时间另算：它可能挂在窗口很深的地方，窗口读得慢时（访达的分栏视图）曾经整个漏掉。
        var start = Walker(window: chosen.window.frame, query: query)
        for menu in openMenus(pid: pid, app: app) { start.walk(menu, inMenu: true) }
        func walked() -> Walker {
            var walker = start
            walker.restart()
            walker.walk(chosen.handle)
            return walker
        }
        var walker = walked()
        // Electron 类 App 可能要先打开这个开关才给网页内容；只在几乎什么都没读到时试一次，开了就留着（关掉元素句柄会失效）。
        if walker.webAreas == 0, walker.found < 10,
           AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
            Thread.sleep(forTimeInterval: 1)
            let second = walked()
            if second.found > walker.found { walker = second }
        }
        let menus = scanMenuBar(app, into: &walker)
        var answer = ScreenshotAnswer.allowed
        if screenshot {
            if walker.hasSecureField { answer = .passwordField }
            else if !chosen.sure { answer = .unsure }
            // 清单没读完，后面可能还有密码框：单独找一遍。
            else if walker.truncated { answer = findSecureField(chosen.handle) }
        }
        return Scan(window: chosen.window, title: string(copy(chosen.handle, kAXTitleAttribute)), items: walker.items, menus: menus,
                    truncated: walker.truncated, screenshot: answer,
                    otherWindows: windows.filter { $0.window.id != chosen.window.id }
                        .map { ($0.window.id, string(copy($0.handle, kAXTitleAttribute))) },
                    pictureWindows: pictureWindows(chosen.window.id), hiddenRows: walker.hiddenRows)
    }

    /// 展开着的菜单各是一扇小窗。
    static func menuWindows(pid: pid_t) -> [ScreenWindow] {
        screenWindows().filter { $0.pid == pid && $0.layer == Int(CGWindowLevelForKey(.popUpMenuWindow)) }
    }

    /// 展开着的菜单，最外面那层。菜单栏里的不算，`scanMenuBar` 会读；网页自己画的也不算。
    private static func openMenus(pid: pid_t, app: AXUIElement) -> [AXUIElement] {
        var menus = elements(copy(app, kAXChildrenAttribute)).filter { string(copy($0, kAXRoleAttribute)) == kAXMenuRole as String }
        // 从小窗上的一点往外找。顶上可能是一排图标（访达），那里读到的是底下的东西：多试几处。
        for window in menuWindows(pid: pid) {
            for part in [0.5, 0.3, 0.7, 0.9] {
                guard let menu = handle(at: CGPoint(x: window.frame.midX, y: window.frame.minY + window.frame.height * part), pid: pid).flatMap(outermostMenu) else { continue }
                if !menus.contains(where: { CFEqual($0, menu) }) { menus.append(menu) }
                break
            }
        }
        return menus
    }

    private static func outermostMenu(_ handle: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = handle, menu: AXUIElement?
        for _ in 0..<12 {
            guard let node = current, let role = string(copy(node, kAXRoleAttribute)) else { break }
            if role == kAXMenuBarItemRole as String { return nil }
            if role == kAXMenuRole as String { menu = node } else if menu != nil, role != kAXMenuItemRole as String { break }
            current = element(copy(node, kAXParentAttribute))
        }
        return menu.flatMap { isInWeb($0) ? nil : $0 }
    }

    /// 只找密码框，别的都不看，所以能走得比清单远得多。找到才不给画面；页面太大没走完就放行：密码框在画面上只显示圆点。
    private static func findSecureField(_ root: AXUIElement) -> ScreenshotAnswer {
        let deadline = Date().addingTimeInterval(2)
        var stack = [root]
        while let handle = stack.popLast(), Date() < deadline {
            var ref: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(handle, [kAXSubroleAttribute, kAXChildrenAttribute] as CFArray,
                                                         AXCopyMultipleAttributeOptions(), &ref) == .success,
                  let values = ref as? [AnyObject], values.count == 2 else { continue }
            if (values[0] as? String) == (kAXSecureTextFieldSubrole as String) { return .passwordField }
            stack += values[1] as? [AXUIElement] ?? []
        }
        return .allowed
    }

    private struct Walker {
        let window: CGRect
        let query: String
        var deadline = Date.distantPast
        var limit = 0
        /// 读到的元素数，不管合不合过滤词。
        var found = 0
        var items: [Item] = []
        var nodes = 0
        var offscreen = 0
        var webAreas = 0
        var truncated = false
        var hasSecureField = false
        /// 长列表里没读的行。
        var hiddenRows = 0
        /// 有的 App 把同一个按钮报两遍（Brave 全屏时的工具栏）。
        private var listed: Set<String> = []

        init(window: CGRect, query: String) {
            self.window = window
            self.query = query
            restart()
        }

        /// 时间和个数从头算，读到的留着。
        mutating func restart() {
            deadline = Date().addingTimeInterval(query.isEmpty ? WindowReader.scanTime : WindowReader.queryScanTime)
            (nodes, found, limit) = (0, 0, items.count + WindowReader.maxElements)
        }

        mutating func walk(_ root: AXUIElement, inMenu: Bool = false, inWeb: Bool = false) {
            _ = visit(root, depth: 0, clip: window, inMenu: inMenu, inWeb: inWeb, insideControl: false)
        }

        /// 返回子树里的文字，给没有名字的按钮当名字。
        private mutating func visit(_ handle: AXUIElement, depth: Int, clip: CGRect, inMenu: Bool, inWeb: Bool, insideControl: Bool, spoken: String = "") -> [String] {
            guard depth <= WindowReader.maxDepth, nodes < WindowReader.maxNodes, items.count < limit, Date() < deadline else {
                truncated = true
                return []
            }
            guard let node = Node(handle) else { return [] }
            nodes += 1
            if node.role == "AXWebArea" { webAreas += 1 }
            let inWeb = inWeb || node.role == "AXWebArea"
            // 网页里的「菜单」画在网页里，不是系统弹出的那种，按普通元素算。
            let inMenu = inMenu || (node.role == "AXMenu" && !inWeb)
            // 滚动区把里面的东西裁到自己的范围；网页区域的矩形是整个页面，不能拿来裁。
            var clip = clip
            if node.role == "AXScrollArea", let frame = node.frame { clip = clip.intersection(frame) }
            // 弹出面板、对话框是另一扇窗，可以伸到窗口外面。
            if node.role == "AXPopover" || node.role == "AXSheet", let frame = node.frame { clip = frame }
            // 密码框里面一概不看：子元素里可能有明文。
            if node.secure {
                hasSecureField = true
                add(node, handle, name: node.name, value: nil, clip: clip, inMenu: inMenu, inWeb: inWeb, at: items.count)
                return []
            }

            let isText = node.role == "AXStaticText"
            let isRealControl = WindowReader.controlRoles.contains(node.role)
            let isControl = isRealControl
                || (WindowReader.maybeControlRoles.contains(node.role) && node.name != nil && WindowReader.canPress(handle))
            // 先占住位置，保证父在前子在后（名字可能要等子树走完才知道）。
            let slot = items.count
            var texts: [String] = []
            for child in children(of: node, handle, depth: depth, inWeb: inWeb, clip: clip) {
                let found = visit(child, depth: depth + 1, clip: clip, inMenu: inMenu, inWeb: inWeb,
                                  // 能点的行、区域里可能装着一大片（Slack 的分组标题里是整组频道）：只有按钮、链接这类才把里面的字收走，
                                  // 别的只略过它名字里已经有的。
                                  insideControl: insideControl || isRealControl, spoken: isControl && !isRealControl ? node.name ?? "" : spoken)
                if texts.count < 4 { texts += found }
            }
            if isText {
                let text = node.name ?? node.value
                // 名字和内容可能是两回事：计算器的显示屏名字叫「编辑字段」，数字在内容里。
                let value = node.value == text ? nil : node.value
                if !insideControl, let text, !spoken.contains(text) { add(node, handle, name: text, value: value, clip: clip, inMenu: inMenu, inWeb: inWeb, at: slot) }
                return text.map { [$0] } ?? []
            }
            if isControl {
                let inner = texts.isEmpty ? nil : texts.joined(separator: " ")
                // 输入框里的字是内容，不是名字：打完字名字不能跟着变。
                let isField = TextInsertionPolicy.textRoles.contains(node.role)
                add(node, handle, name: node.name ?? (isField ? nil : inner), value: node.value ?? (isField ? inner : nil), clip: clip, inMenu: inMenu, inWeb: inWeb, at: slot)
            }
            if node.role == "AXRow", !inWeb, query.isEmpty { mergeRow(node, handle, from: slot, clip: clip, inMenu: inMenu) }
            return node.name.map { [$0] } ?? texts
        }

        /// 一行的几段字合成一条（`GuideRow`）。带过滤词时不合：只剩对得上的那几段，名字就和重新读的对不上了。
        private mutating func mergeRow(_ row: Node, _ handle: AXUIElement, from slot: Int, clip: CGRect, inMenu: Bool) {
            guard slot < items.count, let merged = GuideRow.merge(items[slot...].map(\.element), selected: row.selected) else { return }
            let kept = items[slot...].filter { $0.element.role == GuideRow.disclosure }
            items.removeSubrange(slot...)
            add(row, handle, name: merged.name, value: merged.value, clip: clip, inMenu: inMenu, inWeb: false, at: slot)
            items += kept
        }

        /// 往下读哪些。长列表只读露出来的行（几千封邮件读不完，也不该都交出去）；窗口里先读工具栏，免得名额被列表用光。
        private mutating func children(of node: Node, _ handle: AXUIElement, depth: Int, inWeb: Bool, clip: CGRect) -> [AXUIElement] {
            if !inWeb, query.isEmpty, ["AXTable", "AXOutline", "AXList"].contains(node.role), node.children.count > 20 {
                var visible = WindowReader.elements(WindowReader.copy(handle, kAXVisibleRowsAttribute))
                if visible.isEmpty { visible = WindowReader.elements(WindowReader.copy(handle, kAXVisibleChildrenAttribute)) }
                // 选文件窗口的分栏不报哪些露在外面：自己按位置看。
                if visible.isEmpty { visible = node.children.filter { Node($0)?.frame.map(clip.intersects) ?? true } }
                if !visible.isEmpty, visible.count < node.children.count {
                    hiddenRows += node.children.count - visible.count
                    return (WindowReader.element(WindowReader.copy(handle, kAXHeaderAttribute)).map { [$0] } ?? []) + visible
                }
            }
            guard depth == 0, node.children.count <= 40 else { return node.children }
            let isToolbar = node.children.map { WindowReader.string(WindowReader.copy($0, kAXRoleAttribute)) == "AXToolbar" }
            return zip(node.children, isToolbar).filter(\.1).map(\.0) + zip(node.children, isToolbar).filter { !$0.1 }.map(\.0)
        }

        private mutating func add(_ node: Node, _ handle: AXUIElement, name: String?, value: String?, clip: CGRect, inMenu: Bool, inWeb: Bool,
                                  at slot: Int) {
            guard let frame = node.frame, frame.width > 1, frame.height > 1,
                  listed.insert("\(node.role)|\(name ?? "")|\(frame)").inserted else { return }
            if inMenu, node.role == "AXMenuItem", name == nil { return } // 分隔线
            found += 1
            guard GuideText.matches(name: name, value: value, query) else { return }
            let visible = inMenu || GuideGeometry.visiblePart(frame, in: clip) != nil
            if !visible {
                offscreen += 1
                if offscreen > WindowReader.maxOffscreen { truncated = true; return }
            }
            let place: GuideElement.Place = inMenu ? .openMenu : (visible ? .window : .offscreen)
            let element = GuideElement(role: node.role, name: name, value: node.secure ? nil : value, frameCG: frame, place: place,
                                       enabled: node.enabled, secure: node.secure)
            items.insert(Item(element: element, handle: handle, clip: inMenu ? nil : clip.offsetBy(dx: -window.minX, dy: -window.minY), inWeb: inWeb),
                         at: min(slot, items.count))
        }
    }

    // MARK: - 程序坞

    static let dockBundleID = "com.apple.dock"

    /// 程序坞里的图标，用来指「打开哪个 App」。只要 App 和废纸篓：最小化的窗口带着标题、文件夹名也算内容，都不给，
    /// 这样剩下的和「有哪些 App 开着」是同一类信息，不用另外问用户。
    static func scanDock(pid: pid_t, query: String) throws -> Scan {
        let app = application(pid)
        var items: [Item] = []
        for list in elements(copy(app, kAXChildrenAttribute)) {
            for handle in elements(copy(list, kAXChildrenAttribute)) {
                let subrole = string(copy(handle, kAXSubroleAttribute))
                guard subrole == "AXApplicationDockItem" || subrole == "AXTrashDockItem",
                      let name = string(copy(handle, kAXTitleAttribute)), let frame = frame(of: handle),
                      GuideText.matches(name: name, value: nil, query) else { continue }
                items.append(Item(element: GuideElement(role: "AXDockItem", name: name, value: nil, frameCG: frame, place: .dock), handle: handle, clip: nil))
            }
        }
        guard !items.isEmpty || !query.isEmpty else { throw Failure.unreadable }
        let screen = items.first.flatMap { nearestScreen(to: $0.element.frameCG) } ?? CGDisplayBounds(CGMainDisplayID())
        return Scan(window: ScreenWindow(id: 0, pid: pid, layer: 0, frame: screen, name: nil), title: nil, items: items, menus: [],
                    truncated: false, screenshot: .unsure, otherWindows: [])
    }

    /// 离这个矩形最近的屏幕（CG 坐标）；在屏幕里的距离是 0。
    static func nearestScreen(to frame: CGRect) -> CGRect? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return nil }
        func distance(_ screen: CGRect) -> CGFloat {
            hypot(max(screen.minX - frame.midX, 0, frame.midX - screen.maxX), max(screen.minY - frame.midY, 0, frame.midY - screen.maxY))
        }
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }.min { distance($0) < distance($1) }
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

    // MARK: - 动手前后要看的

    /// 这个元素此刻的样子（类型、名字、能不能用）。按 `look` 时同样的办法取名；没了返回 nil。
    static func reread(_ item: Item) -> GuideElement? {
        if item.element.place == .menuBar || item.element.place == .openMenu {
            guard let node = Node(item.handle), let frame = node.frame else { return nil }
            return GuideElement(role: node.role, name: node.name ?? item.element.name, value: nil, frameCG: frame, place: item.element.place, enabled: node.enabled)
        }
        var walker = Walker(window: CGRect(x: -100_000, y: -100_000, width: 200_000, height: 200_000), query: "")
        walker.walk(item.handle, inWeb: item.inWeb)
        return walker.items.first { CFEqual($0.handle, item.handle) }?.element
    }

    // MARK: - 选中了谁

    /// 键盘焦点所在的元素。光标在文字里（正在改名、写邮件）时是 nil：那时 ⌘⌫、「删除」管的是字。
    /// 菜单开着时系统只说「在 App 上」，给打开它之前的那个（`before`）。
    static func listFocus(pid: pid_t, before: AXUIElement? = nil) -> AXUIElement? {
        let focus = element(copy(application(pid), kAXFocusedUIElementAttribute)), role = focus.flatMap { string(copy($0, kAXRoleAttribute)) }
        if [nil, kAXApplicationRole, kAXMenuRole, kAXMenuItemRole].contains(role) { return menuWindows(pid: pid).isEmpty ? nil : before }
        return TextInsertionPolicy.textRoles.contains(role ?? "") ? nil : focus
    }

    /// `handle` 所在的列表选中了哪几项。说不准的是 nil：不在列表里、列表不报、在网页里，或者它只报看得见的、看得见的又一个都没选。
    static func selection(around handle: AXUIElement) -> GuideSelection? {
        guard let list = list(around: handle), list.isWhole || !list.selected.isEmpty else { return nil }
        return named(list.selected, list.isWhole ? .all : .visible, in: list)
    }

    /// 右键点的 `handle` 在哪一项里：那一项是选中的之一，菜单管的就是选中的那几项，不然只是它（访达实测）。不在列表里的是 nil。
    static func rightClicked(_ handle: AXUIElement) -> GuideSelection? {
        guard let list = list(around: handle), let item = list.item else { return nil }
        guard list.selected.contains(where: { one in list.path.contains { CFEqual($0, one) } }) else { return named([item], .clicked, in: list) }
        return named(list.selected, list.isWhole ? .all : .visible, in: list)
    }

    /// `handle` 在列表的哪一项里，不管选中了谁：每一行都有的「⋯」管的是它那一行。
    static func row(around handle: AXUIElement) -> GuideSelection? {
        list(around: handle).flatMap { list in list.item.map { named([$0], .clicked, in: list) } }
    }

    private static func named(_ items: [AXUIElement], _ kind: GuideSelection.Kind, in list: List) -> GuideSelection {
        let first = items.prefix(GuideSelection.maxShown), origin = frame(of: list.handle)?.origin ?? .zero
        let places = (first + items.dropFirst(first.count).suffix(1)).map { item -> String in
            // SwiftUI 的列表只报露出来的那块在哪，滚一下位置就变：有行号的认行号。
            if string(copy(item, kAXRoleAttribute)) == kAXRowRole, let index = copy(item, kAXIndexAttribute) as? Int { return "\(index)" }
            return frame(of: item).map { "\(Int(($0.minX - origin.x).rounded())),\(Int(($0.minY - origin.y).rounded()))" } ?? ""
        }
        return GuideSelection(kind: kind, names: first.map(title), count: items.count, places: places)
    }

    private struct List {
        let handle: AXUIElement
        let selected: [AXUIElement]
        /// 从点的那个元素往外，到列表为止。
        let path: [AXUIElement]
        /// 其中的哪一层是列表里的一项；点在列表自己身上（空白处、图标之间）时是 nil。
        let item: AXUIElement?
        /// 选中的都报了。
        let isWhole: Bool
    }

    /// 往外找最近的、报选中了谁的列表。网页自己画的选中多半不报，不看。
    private static func list(around handle: AXUIElement) -> List? {
        guard !isInWeb(handle) else { return nil }
        var current: AXUIElement? = handle, path: [AXUIElement] = [], item: AXUIElement?, isInside = false
        for _ in 0..<10 {
            guard let node = current, let role = string(copy(node, kAXRoleAttribute)) else { return nil }
            let isTable = role == "AXOutline" || role == "AXTable", isList = isTable || role == "AXList"
            // 列表套列表（访达的图标视图、画廊）：最里面那层的才是一项，报选中的是外面那层。
            if isList, !isInside { (item, isInside) = (path.last, true) }
            // 访达的桌面是一个 AXGroup。Chromium 的外框、按钮组也是，不是列表也报「选中 0 项」：能改选中的才算列表。
            if isList || role == "AXGroup",
               let selected = (copy(node, kAXSelectedRowsAttribute) ?? copy(node, kAXSelectedChildrenAttribute)) as? [AXUIElement],
               isList || !selected.isEmpty || isSettable(node, kAXSelectedChildrenAttribute) {
                // 表格软件选中的是格子、整列，行是空的：不等于什么都没选。
                if isTable, selected.isEmpty, [kAXSelectedCellsAttribute, kAXSelectedColumnsAttribute].contains(where: { !elements(copy(node, $0)).isEmpty }) { return nil }
                return List(handle: node, selected: selected, path: path, item: isInside ? item : path.last, isWhole: isTable || reportsAll(node))
            }
            path.append(node)
            current = element(copy(node, kAXParentAttribute))
        }
        return nil
    }

    private static func isSettable(_ handle: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(handle, attribute as CFString, &settable) == .success && settable.boolValue
    }

    /// 图标、缩略图只报看得见的那些（NSCollectionView）：整个都在眼前，才算报全了。访达的分栏（NSBrowser）看不见的也报。
    private static func reportsAll(_ list: AXUIElement) -> Bool {
        if ancestor(of: list, role: kAXBrowserRole) != nil { return true }
        guard let frame = frame(of: list), let area = ancestor(of: list, role: kAXScrollAreaRole).flatMap(frame(of:)) else { return false }
        return area.insetBy(dx: -1, dy: -1).contains(frame)
    }

    /// 列表里的一项叫什么：头一个有字的格子里的字（访达是文件名；邮件只有一格，是发件人、时间、标题）。没有字就看图片叫什么（访达的画廊）。
    private static func title(ofItem handle: AXUIElement) -> String? {
        var budget = 80
        func words(_ handle: AXUIElement, _ roles: Set<String>, _ depth: Int = 0) -> [String] {
            budget -= 1
            guard depth < 6, budget > 0, let node = Node(handle), !node.secure else { return [] }
            guard roles.contains(node.role) else { return node.children.flatMap { words($0, roles, depth + 1) } }
            return [TextInsertionPolicy.textRoles.contains(node.role) ? node.value ?? node.name : node.name ?? node.value].compactMap { $0 }
        }
        guard let node = Node(handle) else { return nil }
        for roles in [TextInsertionPolicy.textRoles.union(["AXStaticText"]), ["AXImage"]] {
            for cell in node.role == "AXRow" ? node.children : [handle] {
                let found = words(cell, roles)
                if !found.isEmpty { return GuideText.oneLine(found.joined(separator: " · "), limit: GuideText.maxValueLength) }
            }
        }
        return node.name
    }

    static func isInToolbar(_ handle: AXUIElement) -> Bool { ancestor(of: handle, role: kAXToolbarRole) != nil }

    /// 往外几层里头一个是这种类型的。
    private static func ancestor(of handle: AXUIElement, role: String) -> AXUIElement? {
        var current = element(copy(handle, kAXParentAttribute))
        for _ in 0..<8 {
            guard let node = current else { return nil }
            if string(copy(node, kAXRoleAttribute)) == role { return node }
            current = element(copy(node, kAXParentAttribute))
        }
        return nil
    }

    static func window(of element: AXUIElement) -> AXUIElement? { self.element(copy(element, kAXWindowAttribute)) }

    /// 这个 App 最前面的窗口。
    static func frontWindow(pid: pid_t) -> (id: Int, title: String?)? {
        let app = application(pid)
        return front(readableWindows(pid: pid, app: app), app).map { ($0.window.id, string(copy($0.handle, kAXTitleAttribute))) }
    }

    static func handle(ofWindow id: Int, pid: pid_t) -> AXUIElement? {
        readableWindows(pid: pid, app: application(pid)).first { $0.window.id == id }?.handle
    }

    /// 这个点上最前面的、读得到的窗口是哪扇。
    static func frontWindow(at point: CGPoint, pid: pid_t) -> Int? {
        readableWindows(pid: pid, app: application(pid)).first { $0.window.frame.contains(point) }?.window.id
    }

    /// 这个点上最里面的元素。
    static func handle(at point: CGPoint, pid: pid_t) -> AXUIElement? {
        var found: AXUIElement?
        return AXUIElementCopyElementAtPosition(application(pid), Float(point.x), Float(point.y), &found) == .success ? found : nil
    }

    /// 这个点上的东西叫什么：它自己没名字就看外面几层。
    /// 点下去触发的常是外面那层（图标外面的「删除」链接），所以撤不回来的名字优先。
    static func name(at point: CGPoint, pid: pid_t) -> (name: String?, role: String) {
        var found = handle(at: point, pid: pid)
        var first: (name: String?, role: String) = (nil, ""), risky: (name: String?, role: String)?
        for level in 0..<8 {
            guard let handle = found, let node = Node(handle), node.role != "AXWebArea", node.role != kAXWindowRole as String else { break }
            // 一行字的内容在 value 里。
            let name = node.name ?? (node.role == "AXStaticText" ? node.value : nil)
            if first.role.isEmpty { first.role = node.role }
            if let name, first.name == nil, level < 4 { first = (name, node.role) }
            // 在输入框里：看到的是提示语（「发送给…」），点一下只是放光标。
            if TextInsertionPolicy.textRoles.contains(node.role) { return (name, node.role) }
            if risky == nil, let name, GuideActionPolicy.isPressable(name: name, role: node.role), GuideActionPolicy.click(name: name, role: node.role) == .confirm {
                risky = (name, node.role)
            }
            found = element(copy(handle, kAXParentAttribute))
        }
        return risky ?? first
    }

    /// 最前面那扇窗里的网页还在加载。不是网页、说不清的都当加载完了。
    static func isLoading(pid: pid_t) -> Bool { page(pid: pid)?.isLoading ?? false }

    /// 最前面那扇窗，和它是不是进出全屏时的过渡窗口（没标题、里面什么都没有，或只是一条窄条）。
    static func frontState(pid: pid_t) -> (id: Int, frame: CGRect, isPassing: Bool)? {
        let app = application(pid)
        guard let found = front(readableWindows(pid: pid, app: app), app) else { return nil }
        let frame = found.window.frame
        let isStrip = frame.height < 120 && frame.width > 600
        return (found.window.id, frame, isStrip || ((string(copy(found.handle, kAXTitleAttribute)) ?? "").isEmpty && isEmpty(found.handle)))
    }

    private static func isEmpty(_ window: AXUIElement) -> Bool {
        var queue = [window], seen = 0
        while !queue.isEmpty, seen < 80 {
            let node = queue.removeFirst()
            seen += 1
            let role = string(copy(node, kAXRoleAttribute)) ?? ""
            if role == "AXWebArea" || role == "AXStaticText" || controlRoles.contains(role) { return false }
            queue += elements(copy(node, kAXChildrenAttribute))
        }
        return queue.isEmpty
    }

    /// 光标在网页里面（不是地址栏这类 App 自己的输入框）。
    static func focusIsInWeb(pid: pid_t) -> Bool {
        element(copy(application(pid), kAXFocusedUIElementAttribute)).map(isInWeb) ?? false
    }

    static func isInWeb(_ handle: AXUIElement) -> Bool {
        var node: AXUIElement? = handle
        for _ in 0..<60 {
            guard let current = node else { return false }
            if string(copy(current, kAXRoleAttribute)) == "AXWebArea" { return true }
            node = element(copy(current, kAXParentAttribute))
        }
        return false
    }

    /// 在这里按回车会触发的、撤不回来的按钮叫什么（发送、付款、提交……）；nil = 没有。只看网页里的。
    /// `field` 不给就看光标所在。网页不说哪些东西是一个表单：从输入框往外一层层找，最近的那层里有就算。
    static func submitButton(pid: pid_t, field: AXUIElement?, isSpace: Bool = false, isShifted: Bool = false) -> String? {
        guard let start = field ?? element(copy(application(pid), kAXFocusedUIElementAttribute)), let node = Node(start), isInWeb(start) else { return nil }
        let isText = TextInsertionPolicy.textRoles.contains(node.role) || isEditable(start)
        // 焦点就在按钮、链接、菜单项上：回车、空格都是按它，带不带 ⇧ 都一样。
        if !isText, !["AXCheckBox", "AXRadioButton", "AXWebArea", "AXGroup"].contains(node.role) {
            return node.name.flatMap { GuideActionPolicy.isRisky($0) ? $0 : nil }
        }
        // 多行的输入框里 ⇧↩ 是换行；单行的照样提交。
        guard !isSpace, isText || node.role.hasSuffix("Box") || node.role == "AXRadioButton", !(isShifted && (node.role == "AXTextArea" || isEditable(start) && node.role != "AXTextField")) else { return nil }
        let subrole = string(copy(start, kAXSubroleAttribute))
        if subrole == (kAXSearchFieldSubrole as String) || GuideActionPolicy.isSearch(node.name ?? "") { return nil }
        let secure = kAXSecureTextFieldSubrole as String
        var hasPassword = subrole == secure, names: [String] = [], seen = 0
        let deadline = Date().addingTimeInterval(0.8)
        var inner = start
        while let outer = element(copy(inner, kAXParentAttribute)) {
            var queue = elements(copy(outer, kAXChildrenAttribute)).filter { !CFEqual($0, inner) }
            var next = 0
            while next < queue.count, seen < 500, Date() < deadline {
                let handle = queue[next]
                next += 1
                seen += 1
                switch string(copy(handle, kAXRoleAttribute)) {
                // 还是灰的也算：很多要打了字才亮。
                case "AXButton": Node(handle)?.name.map { names.append($0) }
                case "AXTextField": if string(copy(handle, kAXSubroleAttribute)) == secure { hasPassword = true }
                case "AXStaticText", "AXImage": break
                default: queue += elements(copy(handle, kAXChildrenAttribute))
                }
            }
            if let found = GuideActionPolicy.submitButton(among: names, hasPassword: hasPassword) { return found }
            if seen >= 500 || Date() >= deadline || string(copy(outer, kAXRoleAttribute)) == "AXWebArea" { return nil }
            inner = outer
        }
        return nil
    }

    /// 滑块把手的中心；不是滑块、说不清就是 nil。
    static func knob(of handle: AXUIElement) -> CGPoint? {
        guard string(copy(handle, kAXRoleAttribute)) == "AXSlider", let frame = frame(of: handle) else { return nil }
        if let knob = elements(copy(handle, kAXChildrenAttribute)).first(where: { string(copy($0, kAXRoleAttribute)) == "AXValueIndicator" }),
           let place = self.frame(of: knob), place.width > 0, place.height > 0, frame.insetBy(dx: -4, dy: -4).contains(CGPoint(x: place.midX, y: place.midY)) { return CGPoint(x: place.midX, y: place.midY) }
        func number(_ attribute: String) -> Double? { (copy(handle, attribute) as? NSNumber)?.doubleValue }
        guard let value = number(kAXValueAttribute), let low = number(kAXMinValueAttribute), let high = number(kAXMaxValueAttribute) else { return nil }
        return GuideSlider.knob(in: frame, value: value, min: low, max: high)
    }

    /// 要从字上抓的：列表的一行，和带过滤词找到的、行里的那段字。网页里的不算：整行都拖得动。
    static func hasGrip(_ item: Item) -> Bool { !item.inWeb && ["AXRow", "AXStaticText", "AXTextField"].contains(item.element.role) }

    /// 能抓住的地方（`GuideGrip`）；不用挑、挑不出来为 nil。
    static func grip(of item: Item, in visible: CGRect) -> CGPoint? {
        guard hasGrip(item) else { return nil }
        var stack = [item.handle], texts: [CGRect] = [], images: [CGRect] = [], seen = 0
        while let handle = stack.popLast(), seen < 80 {
            seen += 1
            switch string(copy(handle, kAXRoleAttribute)) {
            case "AXStaticText", "AXTextField": textStart(of: handle, in: visible).map { texts.append($0) }
            case "AXImage": if !canPress(handle) { frame(of: handle).map { images.append($0) } }
            // 按钮、链接上的字不能抓：按下去是按它。
            case let role? where controlRoles.contains(role): break
            default: stack += elements(copy(handle, kAXChildrenAttribute)).reversed()
            }
        }
        return GuideGrip.point(in: visible, texts: texts, images: images)
    }

    /// 第一个字在哪：居中、靠右的字，框的开头是空白。没有字为 nil；问不到、或它滚出去了，用整个框（SwiftUI 的框本来就贴着字）。
    private static func textStart(of handle: AXUIElement, in visible: CGRect) -> CGRect? {
        guard let frame = frame(of: handle),
              [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].contains(where: { string(copy(handle, $0)) != nil }) else { return nil }
        var first = CFRange(location: 0, length: 1), ref: CFTypeRef?, bounds = CGRect.zero
        guard let range = AXValueCreate(.cfRange, &first),
              AXUIElementCopyParameterizedAttributeValue(handle, kAXBoundsForRangeParameterizedAttribute as CFString, range, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXValueGetTypeID(), AXValueGetValue(ref as! AXValue, .cgRect, &bounds),
              bounds.width > 0, bounds.height > 0, bounds.intersects(frame), bounds.intersects(visible) else { return frame }
        return bounds
    }

    /// 还在原处。App 一时没回话也算：没回话不等于走了。
    static func isStill(_ handle: AXUIElement, at place: CGRect) -> Bool {
        AXUIElementSetMessagingTimeout(handle, 0.5)
        var ref: CFTypeRef?
        switch AXUIElementCopyAttributeValue(handle, kAXPositionAttribute as CFString, &ref) {
        case .success: return frame(of: handle) == place
        case .cannotComplete: return true
        default: return false
        }
    }

    /// 最前面那扇窗里的网页；没有网页为 nil。取最大的一块：浏览器的地址栏联想框也可能是用网页画的。
    static func page(pid: pid_t) -> (address: String?, isLoading: Bool)? {
        let app = application(pid)
        guard let window = front(readableWindows(pid: pid, app: app), app)?.handle else { return nil }
        var queue = [window], seen = 0
        var best: (node: AXUIElement, area: CGFloat)?
        while !queue.isEmpty, seen < 400 {
            let node = queue.removeFirst()
            seen += 1
            guard string(copy(node, kAXRoleAttribute)) == "AXWebArea" else {
                queue += elements(copy(node, kAXChildrenAttribute))
                continue
            }
            let area = frame(of: node).map { $0.width * $0.height } ?? 0
            if best == nil || area > (best?.area ?? 0) { best = (node, area) }
        }
        return best.map {
            ((copy($0.node, "AXURL") as? URL)?.absoluteString,
             copy($0.node, "AXLoaded") as? Bool == false || copy($0.node, "AXElementBusy") as? Bool == true)
        }
    }

    /// `inner` 就是 `outer`，或者在它里面。到 App 那一层为止。
    static func contains(_ outer: AXUIElement, _ inner: AXUIElement) -> Bool {
        var current: AXUIElement? = inner
        for _ in 0..<60 {
            guard let node = current, string(copy(node, kAXRoleAttribute)) != kAXApplicationRole as String else { return false }
            if CFEqual(node, outer) { return true }
            current = element(copy(node, kAXParentAttribute))
        }
        return false
    }

    static func value(of element: AXUIElement) -> String? { string(copy(element, kAXValueAttribute)) }

    static func focusedTitle(pid: pid_t) -> String? {
        element(copy(application(pid), kAXFocusedWindowAttribute)).flatMap { string(copy($0, kAXTitleAttribute)) }
    }

    /// 键盘焦点所在的元素：类型、是不是密码框。
    static func focusedField(pid: pid_t) -> (role: String, secure: Bool)? {
        guard let focused = element(copy(application(pid), kAXFocusedUIElementAttribute)) else { return nil }
        let role = string(copy(focused, kAXRoleAttribute)) ?? ""
        // 邮件正文这类整块可编辑的网页，角色不是文本框，照样能打字。
        return (!TextInsertionPolicy.textRoles.contains(role) && isEditable(focused) ? "AXTextArea" : role,
                string(copy(focused, kAXSubroleAttribute)) == (kAXSecureTextFieldSubrole as String))
    }

    static func focusIsSecure(pid: pid_t) -> Bool {
        guard let focused = element(copy(application(pid), kAXFocusedUIElementAttribute)) else { return false }
        return string(copy(focused, kAXSubroleAttribute)) == (kAXSecureTextFieldSubrole as String)
    }

    /// 光标在这个元素（或它里面、外面一层的输入框）里。
    /// 在可编辑的网页内容里（contenteditable、邮件正文）。
    private static func isEditable(_ handle: AXUIElement) -> Bool {
        ["AXHighestEditableAncestor", "AXEditableAncestor"].contains { element(copy(handle, $0)) != nil }
    }

    static func isFocused(_ handle: AXUIElement, pid: pid_t) -> Bool {
        var current = element(copy(application(pid), kAXFocusedUIElementAttribute))
        for _ in 0..<4 {
            guard let node = current else { return false }
            if CFEqual(node, handle) { return true }
            current = element(copy(node, kAXParentAttribute))
        }
        return false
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
            let raw = values[0] as? String ?? ""
            role = raw == "AXWebArea" && WindowReader.isEditable(handle) ? "AXTextArea" : raw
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

    /// 展开着的菜单里的一项。
    struct MenuEntry {
        let name: String?
        /// 连上前面几层：「删除 ▸ 行」光看「行」，看不出是要删东西。
        let fullName: String?
        /// 在第几层，最外面是 1。
        let level: Int
        let hasSubmenu: Bool
    }

    static func menuEntry(_ handle: AXUIElement) -> MenuEntry {
        let name = Node(handle)?.name
        var names = [name].compactMap { $0 }, level = 1, current = element(copy(handle, kAXParentAttribute))
        for _ in 0..<12 {
            guard let node = current, let role = string(copy(node, kAXRoleAttribute)), role == kAXMenuRole as String || role == kAXMenuItemRole as String else { break }
            if role == kAXMenuItemRole as String {
                level += 1
                if let title = string(copy(node, kAXTitleAttribute)), !title.isEmpty { names.insert(title, at: 0) }
            }
            current = element(copy(node, kAXParentAttribute))
        }
        return MenuEntry(name: name, fullName: names.isEmpty ? nil : names.joined(separator: " ▸ "), level: level,
                         hasSubmenu: elements(copy(handle, kAXChildrenAttribute)).contains { string(copy($0, kAXRoleAttribute)) == kAXMenuRole as String })
    }

    /// 这个点上是菜单里的哪一项。网页自己画的菜单也叫 AXMenuItem，但点「允许」不会让它收起，当普通元素：nil。
    static func menuEntry(at point: CGPoint, pid: pid_t) -> MenuEntry? {
        var current = handle(at: point, pid: pid)
        for _ in 0..<4 {
            guard let node = current, let role = string(copy(node, kAXRoleAttribute)), role != kAXMenuRole as String else { return nil }
            if role == kAXMenuItemRole as String { return isInWeb(node) ? nil : menuEntry(node) }
            current = element(copy(node, kAXParentAttribute))
        }
        return nil
    }

    static func canPress(_ handle: AXUIElement) -> Bool {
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
