import AppKit
import ApplicationServices
import Carbon.HIToolbox
import os

/// 替用户动手的五个工具（docs/ai-guide/ACTIONS.md）。总开关单独一个，默认关。
extension AIGuideService {
    struct LogEntry: Identifiable {
        let id = UUID()
        let at = Date()
        let client: String
        let app: String
        let text: String
    }

    nonisolated static var actionsEnabled: Bool { UserDefaults.standard.bool(forKey: AIGuideEnv.actionsKey) }

    func setActionsEnabled(_ on: Bool) {
        objectWillChange.send()
        UserDefaults.standard.set(on, forKey: AIGuideEnv.actionsKey)
        if !on { dropActions() }
    }

    /// 一次操作对着谁。
    private struct Subject {
        let pid: pid_t
        let bundleID: String
        let app: String
        var windowID: Int?
        let item: WindowReader.Item?
        /// 按坐标点的地方，相对窗口左上角。
        var spot: CGPoint?
        let icon: NSImage?
    }

    /// 点的那一下要是打开了菜单，里面的东西管的是谁。
    struct MenuOrigin {
        let pid: pid_t
        /// 点的那个元素；按坐标点、那里读不出来时是 nil。
        let clicked: AXUIElement?
        let isRight: Bool
        /// 打开之前的键盘焦点（光标在文字里时是 nil）。
        let focus: AXUIElement?
        /// 右键、菜单栏、工具栏：管的是谁说得准，可以写进弹窗。内容里的「⋯」说不准：不写，许可照样绑住。
        let isSure: Bool
        /// 点了哪几下打开的（有子菜单的不止一下）。
        var path: [String]
        var openedAt = Date()
        /// 点之前就开着的菜单，和它是怎么打开的。只看菜单栏、工具栏里的：右键总会换成新菜单，内容里的「⋯」本来就不写管的是谁。
        var openBefore: Set<String> = []
        var earlier: [MenuOrigin] = []
    }

    /// 点开着的菜单里的一项，动的是谁。
    private struct MenuTarget {
        /// 写进弹窗的。
        var note = ""
        /// 绑住许可，换了就得重新问；不写进弹窗的也绑。
        var key = "unknown"
        /// 点了哪几下才看得到这一项。nil = 不是我们点开的，许可不留到下一次。
        var path: [String]?
    }

    private struct Stop: Error { let message: String }
    private static func stop(_ text: String) -> Stop { Stop(message: text) }

    func act(_ name: String, _ raw: [String: Any], client: String) async -> MCPToolResult {
        guard Self.actionsEnabled else {
            return .error("The user has not let AI operate apps (Baobox settings, Computer Use). Use point and let them click, or ask them to turn it on.")
        }
        guard Permissions.hasAccessibility else { return .error("Baobox has no \(Permissions.accessibilityName) permission.") }
        guard actingClient == nil else { return .error("Another action is still running. Do one action at a time.") }
        actingClient = client
        usedApproval = nil
        settledInput = GuideInput.count
        defer {
            // 点过、按过，后来却报错退出：选中的可能已经换了，之前的「允许」不能接着用。做成了的在 `finish` 里清过。
            if GuideInput.count != settledInput { dropApprovals(actingPid, client) }
            actingClient = nil
            GuideSession.shared.hideRing()
        }
        let generation = actionGeneration
        do {
            switch name {
            case "click": return try await click(ClickArguments(raw), client, generation)
            case "type": return try await type(TypeArguments(raw), client, generation)
            case "press": return try await press(PressArguments(raw), client, generation)
            case "run_steps": return try await runSteps(raw, client, generation)
            case "drag": return try await drag(DragArguments(raw), client, generation)
            case "scroll": return try await scroll(ScrollArguments(raw), client, generation)
            default: return try await openApp(raw, client, generation)
            }
        } catch let error as GuideArgumentError {
            return .error(error.message)
        } catch let stop as Stop {
            return .error(stop.message)
        } catch {
            return .error("the action failed")
        }
    }

    // MARK: - 工具

    func click(_ arguments: ClickArguments, _ client: String, _ generation: Int) async throws -> MCPToolResult {
        switch arguments.target {
        case .spot(let window, let point): return try await clickSpot(window, point, arguments, client, generation)
        case .element(let id): return try await clickElement(id, arguments, client, generation)
        }
    }

    private func clickElement(_ id: GuideElementID, _ arguments: ClickArguments, _ client: String, _ generation: Int) async throws -> MCPToolResult {
        let subject = try subject(of: id, client)
        try await permit(subject, client, generation)
        let element = try await liveElement(subject)
        let handle = try self.handle(subject), inWeb = subject.item?.inWeb == true
        var entry: WindowReader.MenuEntry?, target: MenuTarget?
        if element.place == .openMenu {
            // 答晚了，菜单已经收起，有的 App 还报得出原来那一项：先说清楚，别再问一遍。
            _ = try rect(await GuideOverlay.look(.element(handle, place: .openMenu, clip: nil), pid: subject.pid, windowID: subject.windowID ?? 0), subject)
            let found = await Self.touching(subject.pid) { WindowReader.menuEntry(handle) }
            (entry, target) = (found, await menuTarget(found, subject))
        }
        let name = entry?.fullName ?? element.name
        let label = (name.map { L("aiguide.log.click \($0)") } ?? L("aiguide.log.clickUnnamed")) + (target?.note ?? "")
        // 打开子菜单不算动手，点里面那项时再问。这时问的话菜单会收起，永远点不到里面。
        if entry?.hasSubmenu != true {
            try await check(GuideActionPolicy.click(name: name, role: element.role, right: arguments.right), label, subject, client, generation, menu: target)
        }
        let rect = try await approach(subject, client, generation)
        var point = CGPoint(x: rect.midX, y: rect.midY)
        // 一整行、一整块：正中间可能是里面的「删除」。
        if ["AXGroup", "AXRow", "AXCell", "AXLink"].contains(element.role) {
            let pid = subject.pid, middle = point
            let inner = await Self.touching(pid) { WindowReader.name(at: middle, pid: pid) }
            if let name = inner.name, name != element.name, Self.verdict(inner, right: arguments.right) == .confirm {
                try await check(.confirm, L("aiguide.log.click \(name)"), subject, client, generation)
                point = try await approach(subject, client, generation).center
            }
        }
        let watch = try await watch(arguments.region, subject, client, generation)
        let mark = Self.mark(point, element.name, arguments, subject)
        let menu: MenuOrigin?
        if let entry { menu = await submenu(entry, mark, subject.pid) } else {
            menu = await opening(handle, mark, inBar: element.place == .menuBar, right: arguments.right, pid: subject.pid)
        }
        try ready(subject, client, generation)
        if let seconds = arguments.hold {
            try await hold(at: point, to: nil, seconds: seconds, subject, client, generation) { [point] in GuideInput.hits(point, handle) }
            return await finish("held for \(seconds) s", label, subject, client, generation, menu: menu, watch: watch)
        }
        let isOwn = subject.pid == Self.ownPID
        let done = await Self.touching(subject.pid) { [point] () -> Bool in
            // 原生控件直接按，不动鼠标；网页里的「按」常常没反应，用真的点击。Baobox 自己的也用真的点击：
            // 「按」会当场跑完按钮的动作，弹出对话框的话就卡在这里了。
            if !arguments.right, !arguments.double, !inWeb, !isOwn, WindowReader.canPress(handle), GuideInput.press(handle) { return true }
            guard GuideInput.hits(point, handle) else { return false }
            GuideInput.click(at: point, right: arguments.right, double: arguments.double)
            return true
        }
        guard done else { throw Self.stop("not_visible: something else is covering the element. Look again.") }
        return await finish("clicked", label, subject, client, generation, menu: menu, watch: watch)
    }

    /// 这一下要是打开了菜单，管的是谁：右键点的那一项，不然是键盘焦点所在的列表。菜单一开系统就不报焦点了，要在点之前看。
    /// 哪种按钮会弹菜单认不准（自己画的「更多」只是普通按钮），每一下都记。
    private func opening(_ handle: AXUIElement?, _ mark: String, inBar: Bool = false, right: Bool, pid: pid_t) async -> MenuOrigin {
        var earlier = await ownMenu(pid)
        earlier?.earlier = []
        return await Self.touching(pid) { [earlier] in
            let isBar = !right && (inBar || handle.map(WindowReader.isInToolbar) == true)
            // 从一个菜单换到另一个：焦点还是打开头一个之前的那个。
            return MenuOrigin(pid: pid, clicked: handle, isRight: right, focus: WindowReader.listFocus(pid: pid, before: earlier?.focus),
                              isSure: right || isBar, path: [mark], openBefore: isBar ? Self.openMenus(pid) : [], earlier: earlier.map { [$0] } ?? [])
        }
    }

    /// 在菜单里点了一项：后面还有一层就还是这个菜单，不然它已经收起了。先前翻过的别的子菜单不留。
    private func submenu(_ entry: WindowReader.MenuEntry, _ mark: String, _ pid: pid_t) async -> MenuOrigin? {
        guard entry.hasSubmenu, var menu = await ownMenu(pid) else { return nil }
        menu.path = menu.path.prefix(entry.level) + [mark]
        return menu
    }

    /// 点的是什么、在哪、怎么点的。
    private static func mark(_ point: CGPoint, _ name: String?, _ arguments: ClickArguments, _ subject: Subject) -> String {
        "\(subject.windowID ?? 0) \(point) \(arguments.right) \(arguments.double) \(arguments.hold ?? 0) \(name ?? "")"
    }

    /// 我们打开的那个菜单。用户之后点过、按过键，它就已经收起了：现在开着的是用户自己打开的，管的是谁不知道。
    private func ownMenu(_ pid: pid_t) async -> MenuOrigin? {
        guard let menu = menuOrigin, menu.pid == pid, !GuideSession.userPressed(since: menu.openedAt) else { return nil }
        guard !menu.openBefore.isEmpty else { return menu }
        // 没有新的菜单，之前那个还开着：这一下没起作用（访达开着右键菜单时，工具栏上的按钮按不动），管的还是原来的。
        let open = await Self.touching(pid) { Self.openMenus(pid) }
        return !open.isEmpty && open.isSubset(of: menu.openBefore) ? menu.earlier.first : menu
    }

    /// 此刻开着的菜单。光认小窗的编号不够：从「编辑」换到「文件」，访达用的是同一扇（实测），所以连位置一起。
    private nonisolated static func openMenus(_ pid: pid_t) -> Set<String> {
        Set(WindowReader.menuWindows(pid: pid).map { "\($0.id) \($0.frame.origin)" })
    }

    private func menuTarget(_ entry: WindowReader.MenuEntry, _ subject: Subject) async -> MenuTarget {
        guard let menu = await ownMenu(subject.pid) else { return MenuTarget() }
        let (clicked, chosen) = await Self.touching(menu.pid) {
            // 每一行都有的「⋯」，管的是它那一行。
            (menu.clicked.flatMap(menu.isRight ? WindowReader.rightClicked : WindowReader.row(around:)),
             menu.isRight ? nil : menu.focus.flatMap(WindowReader.selection(around:)))
        }
        let who = menu.isRight || !menu.isSure ? clicked : chosen
        let isNamed = menu.isSure && entry.level == 1 && GuideActionPolicy.actsOnSelection(menuItem: entry.name ?? "")
        return MenuTarget(note: isNamed ? who.map(Self.note) ?? "" : "", key: "\(clicked?.key ?? "") \(chosen?.key ?? "")",
                          path: Array(menu.path.prefix(entry.level)))
    }

    /// 写在动作后面：「（选中的是「资料01.txt」、「资料02.txt」等 5 项）」。
    static func note(_ selection: GuideSelection) -> String {
        let shown = selection.shown, count = selection.count
        // 只有一项又读不出名字、什么都没选：没什么可写的。
        guard !shown.isEmpty || count > 1 else { return "" }
        var who = shown.map { L("aiguide.selection.name \($0)") }.joined(separator: L("aiguide.selection.separator"))
        if shown.isEmpty {
            who = L("aiguide.selection.count \(count)")
        } else if count > shown.count {
            who = L("aiguide.selection.more \(who) \(count)")
        }
        switch selection.kind {
        case .all: return L("aiguide.selection.all \(who)")
        case .visible: return L("aiguide.selection.visible \(who)")
        case .clicked: return L("aiguide.selection.clicked \(who)")
        }
    }

    /// 画出来的东西（游戏棋盘、图表）没有元素，按坐标点。那里要是有个叫「删除」的，照样先问。
    private func clickSpot(_ window: Int, _ spot: CGPoint, _ arguments: ClickArguments, _ client: String, _ generation: Int) async throws -> MCPToolResult {
        let subject = try spotSubject(window, spot, client), pid = subject.pid
        try await permit(subject, client, generation)
        var point = try await approach(subject, client, generation).center
        let target = point
        let (found, entry) = await Self.touching(pid) { (WindowReader.name(at: target, pid: pid), WindowReader.menuEntry(at: target, pid: pid)) }
        var item: MenuTarget?
        if let entry { item = await menuTarget(entry, subject) }
        let name = entry?.fullName ?? found.name
        let label = (name.map { L("aiguide.log.click \($0)") } ?? L("aiguide.log.clickSpot \(Int(spot.x)) \(Int(spot.y))")) + (item?.note ?? "")
        let verdict = Self.verdict((name, entry == nil ? found.role : kAXMenuItemRole as String), right: arguments.right)
        if verdict != .allowed, entry?.hasSubmenu != true {
            try await check(verdict, label, subject, client, generation, menu: item)
            point = try await approach(subject, client, generation).center
            // 等用户回答的工夫，那里可能换成了别的。
            let spot = point
            guard await Self.touching(pid, { WindowReader.name(at: spot, pid: pid) }) == found else {
                throw entry == nil ? Self.stop("target_changed: something else is at that spot now. Look again.") : menuClosed
            }
        }
        let watch = try await watch(arguments.region, subject, client, generation)
        let final = point, handle = await Self.touching(pid) { WindowReader.handle(at: final, pid: pid) }
        let mark = Self.mark(final, found.name, arguments, subject)
        let menu: MenuOrigin?
        if let entry { menu = await submenu(entry, mark, pid) } else { menu = await opening(handle, mark, right: arguments.right, pid: pid) }
        try ready(subject, client, generation)
        if let seconds = arguments.hold {
            try await hold(at: final, to: nil, seconds: seconds, subject, client, generation) { GuideInput.hits(final, pid: pid, windowID: window) }
            return await finish("held for \(seconds) s", label, subject, client, generation, menu: menu, watch: watch)
        }
        let done = await Self.touching(pid) { () -> Bool in
            guard GuideInput.hits(final, pid: pid, windowID: window) else { return false }
            GuideInput.click(at: final, right: arguments.right, double: arguments.double)
            return true
        }
        guard done else { throw Self.stop("not_visible: something else is covering that spot. Look again.") }
        return await finish("clicked", label, subject, client, generation, menu: menu, watch: watch)
    }

    private static func verdict(_ found: (name: String?, role: String), right: Bool = false) -> GuideActionPolicy.Verdict {
        guard let name = found.name, GuideActionPolicy.isPressable(name: name, role: found.role) || found.role != "AXStaticText" else { return .allowed }
        return GuideActionPolicy.click(name: name, role: found.role, right: right)
    }

    private func spotSubject(_ window: Int, _ spot: CGPoint, _ client: String) throws -> Subject {
        let snapshot = try snapshot(window: window, client: client)
        guard mayLook(client, snapshot.bundleID) else { throw Self.stop("You may not look at \(snapshot.appName). Call look first to ask the user.") }
        return Subject(pid: snapshot.pid, bundleID: snapshot.bundleID, app: snapshot.appName, windowID: window, item: nil, spot: spot,
                       icon: NSRunningApplication(processIdentifier: snapshot.pid)?.icon)
    }

    /// 从一处拖到同一扇窗的另一处：滑块、排序、把文件拖进文件夹。
    private func drag(_ arguments: DragArguments, _ client: String, _ generation: Int) async throws -> MCPToolResult {
        let subject: Subject
        switch arguments.from {
        case .element(let id): subject = try self.subject(of: id, client)
        case .spot(let window, let point): subject = try spotSubject(window, point, client)
        }
        guard let windowID = subject.windowID else { throw Self.stop("target_gone: look again.") }
        try await permit(subject, client, generation)
        let pid = subject.pid, item = subject.item
        let target: GuideOverlay.Source, targetItem: WindowReader.Item?
        switch arguments.to {
        case .element(let id):
            let end = try self.subject(of: id, client)
            guard end.pid == pid, end.windowID == windowID, let found = end.item else { throw Self.stop("Both ends of a drag must be in the same window.") }
            target = .element(found.handle, place: found.element.place, clip: found.clip)
            targetItem = found
        case .spot(let spot):
            target = .area(CGRect(x: spot.x - 1, y: spot.y - 1, width: 2, height: 2))
            targetItem = nil
        }
        /// 两头都没被别的窗口盖着。
        let isClear: (CGPoint, CGPoint) -> Bool = { from, to in
            (item.map { GuideInput.hits(from, $0.handle) } ?? GuideInput.hits(from, pid: pid, windowID: windowID)) && GuideInput.hits(to, pid: pid, windowID: windowID)
        }
        /// 两头此刻在哪。
        func ends(raised: Bool = false) async throws -> (from: CGPoint, to: CGPoint) {
            let rect = try await approach(subject, client, generation)
            let held = await Self.touching(pid) { item.flatMap { WindowReader.knob(of: $0.handle) ?? WindowReader.grip(of: $0, in: rect) } }
            if let targetItem {
                let live = await Self.touching(pid) { WindowReader.reread(targetItem) }
                guard live?.role == targetItem.element.role, live?.name == targetItem.element.name else {
                    throw Self.stop("target_changed: the place to drop on is gone or is something else now. Look again.")
                }
            }
            let from = held ?? rect.center, sight = await GuideOverlay.look(target, pid: pid, windowID: windowID)
            // `approach` 只看了起点那个东西的正中间：抓的地方、放的地方被盖着，就把窗口提到前面再算一遍。
            var isCovered = false
            switch sight {
            case .visible(let end): isCovered = !(await Self.touching(pid) { isClear(from, end.center) })
            case .covered: isCovered = true
            default: break
            }
            if isCovered, !raised, item?.element.place != .openMenu {
                try await bringForward(subject, client, generation)
                return try await ends(raised: true)
            }
            return (from, try self.rect(sight, subject).center)
        }
        var (from, to) = try await ends()
        let names = await Self.touching(pid) { [from, to] in [item?.element.name ?? WindowReader.name(at: from, pid: pid).name, WindowReader.name(at: to, pid: pid).name] }
        let label = names[0].map { L("aiguide.log.drag \($0)") } ?? L("aiguide.log.dragUnnamed")
        // 拖到「废纸篓」上、拖「滑动付款」：和点它们一样先问。
        if let risky = names.compactMap({ $0 }).first(where: GuideActionPolicy.isRisky) {
            try await check(.confirm, L("aiguide.log.dragRisky \(risky)"), subject, client, generation, place: "\(arguments.to)")
            (from, to) = try await ends()
        }
        let watch = try await watch(arguments.region, subject, client, generation)
        let row = item.flatMap { WindowReader.hasGrip($0) ? $0.handle : nil }
        let before = await Self.touching(pid) { row.flatMap(WindowReader.frame) }
        let start = from, end = to
        Self.pageLog.notice("drag \(Int(start.x)),\(Int(start.y)) to \(Int(end.x)),\(Int(end.y))")
        try ready(subject, client, generation)
        try await hold(at: start, to: end, seconds: arguments.seconds, subject, client, generation) { isClear(start, end) }
        // 拖走的那一行还在原处：App 可能还没更新完（访达挪文件要一会儿），读早了会说它还在。
        let deadline = Date().addingTimeInterval(1)
        while let row, let before, Date() < deadline, await Self.touching(pid, { WindowReader.isStill(row, at: before) }) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return await finish("dragged", label, subject, client, generation, watch: watch)
    }

    /// 按住（给了 `to` 就拖过去）再松开。中途用户叫停或自己动了鼠标：退回原处再松，不能把东西丢在半路上。
    private func hold(at start: CGPoint, to end: CGPoint?, seconds: Double, _ subject: Subject, _ client: String, _ generation: Int,
                      hits: @escaping () -> Bool) async throws {
        let pid = subject.pid
        let pressed = await Self.touching(pid) { () -> Bool in
            guard hits() else { return false }
            GuideInput.mouse(.mouseMoved, at: start)
            usleep(20_000)
            GuideInput.mouse(.leftMouseDown, at: start)
            return true
        }
        if pressed { heldAt = start }
        defer { heldAt = nil }
        guard pressed else { throw Self.stop("not_visible: something else is covering it. Look again.") }
        func pause(_ time: Double) async throws {
            try? await Task.sleep(nanoseconds: UInt64(time * 1_000_000_000))
            try stillGoing(client, generation)
            guard GuideSession.shared.userIsQuiet else { throw Self.stop("user_active: the user is using the mouse or keyboard.") }
        }
        do {
            let began = Date()
            if let end {
                try await pause(0.15)
                while true {
                    let part = min(Date().timeIntervalSince(began) / (seconds + 0.15), 1)
                    GuideInput.mouse(.leftMouseDragged, at: CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
                    if part >= 1 { break }
                    try await pause(0.016)
                }
                // 停一下再松：放下的地方要时间亮起来。
                try await pause(0.2)
            } else {
                while Date().timeIntervalSince(began) < seconds { try await pause(0.05) }
            }
        } catch {
            if let end {
                // 还没拖就停下，原地松手等于点了一下：点在已经选中的文件名上，访达会进入改名。先挪开一点再回来，算一次取消的拖动。
                GuideInput.mouse(.leftMouseDragged, at: CGPoint(x: start.x + (end.x < start.x ? -8 : 8), y: start.y + (end.y < start.y ? -8 : 8)))
                usleep(20_000)
                GuideInput.mouse(.leftMouseDragged, at: start)
            }
            GuideInput.mouse(.leftMouseUp, at: start)
            dropApprovals(subject.pid, client)
            throw Self.stop("Let go early, back where it started. Look before you try again. \(Self.message(of: error))")
        }
        GuideInput.mouse(.leftMouseUp, at: end ?? start)
    }

    /// 在网页里按这个键会触发撤不回来的按钮：问用户，返回按钮名。
    private func submitButton(_ key: GuideKey, field: AXUIElement? = nil, _ subject: Subject) async -> String? {
        let pid = subject.pid, isSpace = key.name == "space"
        guard key.name == "return" || isSpace else { return nil }
        let isShifted = key.shift || key.option
        return await Self.touching(pid) { WindowReader.submitButton(pid: pid, field: field, isSpace: isSpace, isShifted: isShifted) }
    }

    func type(_ arguments: TypeArguments, _ client: String, _ generation: Int) async throws -> MCPToolResult {
        let label = arguments.enter ? L("aiguide.log.typeEnter \(arguments.text.count)") : L("aiguide.log.type \(arguments.text.count)")
        // 弹窗里只写字数。许可认内容：换一句一样长的，得重新问。
        let words = "\(arguments.text.hashValue)"
        /// 打完要按回车的，和 `press` 按回车同一个规矩；先问再打。
        func checkEnter(_ subject: inout Subject) async throws {
            guard arguments.enter else { return }
            let verdict = GuideActionPolicy.press(try GuideKey(parsing: "return"), inPassword: false, bundleID: subject.bundleID)
            if verdict == .confirm { try await pin(&subject, client) }
            try await check(verdict, label, subject, client, generation, place: words)
        }
        var submits: String?
        /// 网页表单里按回车等于点提交。
        func checkSubmit(_ subject: inout Subject) async throws {
            guard arguments.enter else { return }
            submits = await submitButton(try GuideKey(parsing: "return"), field: subject.item?.handle, subject)
            guard let submits else { return }
            try await pin(&subject, client)
            try await check(.confirm, L("aiguide.log.enterSubmits \(submits)"), subject, client, generation, place: words)
        }
        var subject: Subject
        var isUnsure = false
        switch arguments.target {
        case .element(let id):
            subject = try self.subject(of: id, client)
            try await permit(subject, client, generation)
            let element = try await liveElement(subject)
            try await check(GuideActionPolicy.type(role: element.role, secure: element.secure), label, subject, client, generation)
            try await checkEnter(&subject)
            try await checkSubmit(&subject)
            try await putCursor(in: subject, client, generation)
        case .cursor(let app):
            subject = try appSubject(app, window: arguments.window)
            try await permit(subject, client, generation)
            try await checkEnter(&subject)
            try await bringForward(subject, client, generation)
            try await checkFrontWindow(subject, client)
            try await checkPage(subject)
            try await checkSubmit(&subject)
            if submits != nil {
                // 刚问过，焦点可能不在了。
                try await bringForward(subject, client, generation)
                try await checkFrontWindow(subject, client)
            }
            let pid = subject.pid
            let field = await Self.touching(pid) { WindowReader.focusedField(pid: pid) } ?? (role: "", secure: false)
            isUnsure = GuideActionPolicy.maybeText(role: field.role, secure: field.secure)
            Self.pageLog.notice("typing at the cursor: role \(field.role, privacy: .public), unsure \(isUnsure)")
            if !isUnsure {
                try await check(GuideActionPolicy.type(role: field.role, secure: field.secure), label, subject, client, generation)
            }
        }
        try ready(subject, client, generation)
        try await enterText(arguments, subject, client, generation, force: isUnsure)
        let unsure = isUnsure ? ". Baobox could not tell whether the cursor is in a text field: check that the text is there (read_picture=true if it is not listed)" : ""
        var leaving: LeavingPage?
        if arguments.enter {
            do {
                // 有的「发送」要打了字才出现。
                if let button = await submitButton(try GuideKey(parsing: "return"), subject), button != submits {
                    throw Self.stop("Return would trigger \"\(button)\", which the user has to allow first")
                }
                // 慢的先做，最后一道检查紧挨着按键。
                leaving = await leavingPage(subject)
                try ready(subject, client, generation)
            } catch let stop as Stop {
                // 字已经进去了，得说清楚：再打一遍就成了两份。
                record(L("aiguide.log.type \(arguments.text.count)"), subject, client)
                dropApprovals(subject.pid, client)
                let reason = stop.message.replacingOccurrences(of: ", so nothing was done. Try again in a moment", with: "")
                throw Self.stop("The text was entered, but return was not pressed. Do not type it again: look, then press return. Reason: \(reason)")
            }
            let pid = subject.pid, key = try GuideKey(parsing: "return")
            await Self.touching(pid) { GuideInput.press(key, pid: pid) }
        }
        return await finish((arguments.enter ? "typed and pressed return" : "typed") + unsure, label, subject, client, generation, leaving: leaving)
    }

    /// 圈住输入框，把光标放进去，读回确认。
    private func putCursor(in subject: Subject, _ client: String, _ generation: Int) async throws {
        let rect = try await approach(subject, client, generation)
        let handle = try self.handle(subject), pid = subject.pid
        let point = CGPoint(x: rect.midX, y: rect.midY)
        try ready(subject, client, generation)
        func isFocused() async -> Bool {
            for _ in 0..<6 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if await Self.touching(pid, { WindowReader.isFocused(handle, pid: pid) }) { return true }
            }
            return false
        }
        await Self.touching(pid) { GuideInput.focus(handle) }
        if await isFocused() { return }
        try ready(subject, client, generation)
        let clicked = await Self.touching(pid) { () -> Bool in
            guard GuideInput.hits(point, handle) else { return false }
            GuideInput.click(at: point, right: false, double: false)
            return true
        }
        if clicked, await isFocused() { return }
        throw Self.stop("Could not put the cursor in this field. Click it, look again, then type.")
    }

    /// 光标已经在位，写进去。
    private func enterText(_ arguments: TypeArguments, _ subject: Subject, _ client: String, _ generation: Int, force: Bool) async throws {
        let pid = subject.pid
        if arguments.replace {
            // 已经是这段字了：再写一遍，有的输入框会变成两份。
            if let handle = subject.item?.handle, await Self.touching(pid, { WindowReader.value(of: handle) }) == arguments.text { return }
            await Self.touching(pid) {
                if let key = try? GuideKey(parsing: "cmd+a") { GuideInput.press(key, pid: pid) }
                usleep(80_000)
            }
            try ready(subject, client, generation)
        }
        guard !IsSecureEventInputEnabled() else { throw Self.stop("A password field is active somewhere. Baobox does not type now.") }
        let result = await TextInserter.insert(arguments.text, into: NSRunningApplication(processIdentifier: pid),
                                               // 直接改输入框的值，App 不当是用户打的（浏览器地址栏改完按回车不跳转）：一律粘贴。
                                               mode: force ? .forcePaste : .alwaysPaste, copyOnFailure: false,
                                               checkKeyboardBeforePaste: true) { [weak self] in
            (try? self?.ready(subject, client, generation)) != nil
        }
        do { try stillGoing(client, generation) } catch let stop as Stop where result.inserted {
            record(L("aiguide.log.type \(arguments.text.count)"), subject, client)
            throw Self.stop("The text was entered; do not type it again. \(stop.message)")
        }
        guard result.inserted else { throw Self.stop("The text could not be entered. Click the field, look again and retry.") }
    }

    private func appSubject(_ wanted: String, window: Int?) throws -> Subject {
        let app = try Self.resolve(wanted).get()
        return Subject(pid: app.processIdentifier, bundleID: app.bundleIdentifier ?? Self.name(of: app), app: Self.name(of: app),
                       windowID: window, item: nil, icon: app.icon)
    }

    /// 只说了 App 的（按键、打在光标处）：最前面得是指定的那扇窗；没指定的话，得是这个 AI 读过的，免得按进用户的另一扇窗。返回最前面的是哪扇。
    @discardableResult
    private func checkFrontWindow(_ subject: Subject, _ client: String) async throws -> Int? {
        let pid = subject.pid
        guard let front = await Self.touching(pid, { WindowReader.frontWindow(pid: pid) }) else {
            if let wanted = subject.windowID { throw Self.stop("Window \(wanted) of \(subject.app) is not on the current desktop.") }
            return nil
        }
        let title = front.title.map { " \"\(GuideText.oneLine($0, limit: GuideText.maxValueLength))\"" } ?? ""
        if let wanted = subject.windowID {
            guard front.id == wanted else { throw Self.stop("Window \(wanted) could not be brought to the front; window \(front.id)\(title) is there. Nothing was done.") }
        } else if !hasRead(front.id, pid: pid, client: client) {
            throw Self.stop("Nothing was done: the front window of \(subject.app) is \(front.id)\(title), which you have not read. Look at it first, or give window.")
        }
        return front.id
    }

    /// 要问用户、又没说哪扇窗的：认准此刻最前面那扇。等回答的工夫换了窗，许可不能跟过去。
    private func pin(_ subject: inout Subject, _ client: String) async throws {
        if subject.windowID == nil { subject.windowID = try await checkFrontWindow(subject, client) }
    }

    func press(_ arguments: PressArguments, _ client: String, _ generation: Int) async throws -> MCPToolResult {
        var subject = try appSubject(arguments.app, window: arguments.window)
        try await permit(subject, client, generation)
        let pid = subject.pid
        func verdict(_ key: GuideKey) async -> GuideActionPolicy.Verdict {
            let inPassword = await Self.touching(pid) { WindowReader.focusIsSecure(pid: pid) } || IsSecureEventInputEnabled()
            return GuideActionPolicy.press(key, inPassword: inPassword, bundleID: subject.bundleID)
        }
        let all = arguments.keys.map(\.text).joined(separator: " ")
        var label = L("aiguide.log.press \(all)")
        // ⌘⌫ 之前先看列表里选中的是谁，弹窗里写上。先把窗口带到前面：读得准，用户也看得到。
        var asked: (chosen: GuideSelection?, title: String?)
        if arguments.keys.contains(where: \.actsOnSelection) {
            try await bringForward(subject, client, generation)
            try await checkFrontWindow(subject, client)
            asked = await Self.focusedSelection(pid, before: await ownMenu(pid)?.focus)
            if let refusal = asked.chosen?.refusal(arguments.keys) { throw Self.stop(refusal) }
            if let chosen = asked.chosen { label += Self.note(chosen) }
        }
        // 要问的先问完再开始按：按到一半停下来问，重来时前面的键会重复。
        if arguments.keys.contains(where: { GuideActionPolicy.press($0, inPassword: false, bundleID: subject.bundleID) == .confirm }) {
            try await pin(&subject, client)
            try await check(.confirm, label, subject, client, generation, place: asked.chosen?.key ?? "")
        }
        try await bringForward(subject, client, generation)
        try await checkFrontWindow(subject, client)
        // 要按的头一个键会触发「提交」这类按钮：先问。后面的键到时候才知道焦点在哪，见循环里。
        var allowed: String?
        if let first = arguments.keys.first, let button = await submitButton(first, subject) {
            try await pin(&subject, client)
            try await check(.confirm, L("aiguide.log.enterSubmits \(button)"), subject, client, generation)
            allowed = button
            try await bringForward(subject, client, generation)
            try await checkFrontWindow(subject, client)
        }
        let watch = try await watch(arguments.region, subject, client, generation)
        let isTerminal = TextInsertionPolicy.isTerminal(bundleID: subject.bundleID)
        var pressed: [String] = []
        var leaving: LeavingPage?
        do {
            for key in arguments.keys {
                // 前面的键可能移动了焦点、换了页，每一下都重新看。
                if case .forbidden(let reason) = await verdict(key) { throw Self.stop(reason) }
                // 一个字一个字地按会过输入法：拼音开着时，数字成了选字（「play2048.co」变成「play08.co」）。
                if key.isCharacter, !isTerminal, let field = await Self.touching(pid, { WindowReader.focusedField(pid: pid) }),
                   TextInsertionPolicy.textRoles.contains(field.role) {
                    throw Self.stop("The cursor is in a text field. Use type with app and text instead of pressing letters: an input method can change them.")
                }
                try await checkPage(subject)
                if let button = await submitButton(key, subject), !(pressed.isEmpty && button == allowed) {
                    throw Self.stop("\(key.text) would trigger \"\(button)\" here, which the user has to allow first. Press \(key.text) on its own.")
                }
                leaving = key.text == "return" ? await leavingPage(subject) : nil
                // 等用户回答的工夫、前面的键，都可能换掉选中的：和弹窗里写的不一样就不按。弹窗里没写的，这时也不能冒出来一个。
                // 菜单还开着（没弹窗、没收起）就读不到，也不按：那时按键归菜单管。
                if key.actsOnSelection {
                    let now = await Self.focusedSelection(pid)
                    // 换了文件夹，同一个位置可能是同名的另一个文件：连窗口标题一起比。
                    guard now.chosen == asked.chosen, now.chosen == nil || now.title == asked.title else {
                        throw Self.stop("target_changed: the selection is not what it was when the user was asked. Nothing was deleted. Look again.")
                    }
                }
                try ready(subject, client, generation)
                await Self.touching(pid) { GuideInput.press(key, pid: pid) }
                pressed.append(key.text)
            }
        } catch let stop as Stop where !pressed.isEmpty {
            let done = pressed.joined(separator: " ")
            record(L("aiguide.log.press \(done)"), subject, client)
            dropApprovals(subject.pid, client)
            throw Self.stop("Only pressed: \(done). The rest was not pressed. \(stop.message)")
        }
        return await finish("pressed \(all)", label, subject, client, generation, leaving: leaving, watch: watch)
    }

    /// 键盘焦点所在的列表里选中的那几项，和窗口标题。`before`：菜单开着的话，打开它之前的焦点。
    private static func focusedSelection(_ pid: pid_t, before: AXUIElement? = nil) async -> (chosen: GuideSelection?, title: String?) {
        await touching(pid) { (WindowReader.listFocus(pid: pid, before: before).flatMap(WindowReader.selection(around:)), steadyTitle(pid)) }
    }

    /// 比较用的窗口标题。右键菜单开着时系统不报焦点在哪扇窗，看最前面那扇。
    private nonisolated static func steadyTitle(_ pid: pid_t) -> String? {
        (WindowReader.focusedTitle(pid: pid) ?? WindowReader.frontWindow(pid: pid)?.title).map(GuideText.steadyTitle)
    }

    private func scroll(_ arguments: ScrollArguments, _ client: String, _ generation: Int) async throws -> MCPToolResult {
        let subject = try subject(of: arguments.element, client)
        try await permit(subject, client, generation)
        let rect = try await approach(subject, client, generation)
        let point = CGPoint(x: rect.midX, y: rect.midY), handle = try self.handle(subject)
        try ready(subject, client, generation)
        let done = await Self.touching(subject.pid) { () -> Bool in
            guard GuideInput.hits(point, handle) else { return false }
            GuideInput.scroll(at: point, dx: arguments.dx, dy: arguments.dy)
            return true
        }
        guard done else { throw Self.stop("not_visible: something else is covering the element. Look again.") }
        return await finish("scrolled", L("aiguide.log.scroll"), subject, client, generation)
    }

    private func openApp(_ raw: [String: Any], _ client: String, _ generation: Int) async throws -> MCPToolResult {
        guard let wanted = GuideArguments.text(raw["app"]) else { throw GuideArgumentError(message: "app is required") }
        var url: URL?
        if case .success(let running) = Self.resolve(wanted, exactOnly: true), running.activationPolicy == .regular { url = running.bundleURL }
        if url == nil { url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: wanted) }
        if url == nil { url = await Self.inBackground { Self.installedApp(named: wanted) } }
        // 只有名字对得上一部分的放最后：没开微信时，不能打开正在运行的「微信开发者工具」。
        if url == nil, case .success(let running) = Self.resolve(wanted), running.activationPolicy == .regular { url = running.bundleURL }
        let own = Bundle.main.bundleIdentifier
        if url == nil, [own, "baobox"].contains(wanted.lowercased()) { url = Bundle.main.bundleURL }
        guard let url, let bundleID = Bundle(url: url)?.bundleIdentifier else {
            throw Self.stop("No app called \"\(GuideText.oneLine(wanted, limit: 60))\" is installed.")
        }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards])
        var subject = Subject(pid: 0, bundleID: bundleID, app: name, windowID: nil, item: nil, icon: NSWorkspace.shared.icon(forFile: url.path))
        try await permit(subject, client, generation)
        // 切 App 会抢走键盘焦点，也等用户停手。
        try await waitForUser(subject, client, generation)
        try ready(subject, client, generation, needsFront: false)
        if bundleID == own {
            // 菜单栏 App 没有主窗口：打开设置。
            AIGuideTool.openSettings()
            try? await Task.sleep(nanoseconds: 500_000_000)
            subject = Subject(pid: Self.ownPID, bundleID: bundleID, app: name, windowID: nil, item: nil, icon: nil)
            return await finish("opened", L("aiguide.log.open"), subject, client, generation)
        }
        if !NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == bundleID }) {
            let isRevoked = await Self.inBackground { Self.isRevoked(url) }
            try stillGoing(client, generation)
            guard !isRevoked else {
                throw Self.stop("\(name) was not opened: its developer's certificate has been revoked, and macOS would move the app to the Trash as malware. Tell the user; they may need a current version from the developer.")
            }
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        // 冷启动可能停在系统的「确定要打开吗」上，一直不回来：不能一直等。
        var opened: Result<NSRunningApplication, Error>?
        Task { @MainActor in
            do { opened = .success(try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)) } catch { opened = .failure(error) }
        }
        for _ in 0..<150 where opened == nil {
            try await Task.sleep(nanoseconds: 100_000_000)
            try stillGoing(client, generation)
        }
        guard let opened else { throw Self.stop("\(name) is taking long to open. The Mac may be asking the user something. Look again in a moment.") }
        let app: NSRunningApplication
        switch opened {
        case .success(let value): app = value
        case .failure(let error): throw Self.stop("\(name) could not be opened. macOS says: \(GuideText.oneLine(error.localizedDescription, limit: 200))")
        }
        let pid = app.processIdentifier
        subject = Subject(pid: pid, bundleID: bundleID, app: name, windowID: nil, item: nil, icon: nil)
        // 等它到前台、窗口出来（切桌面、冷启动都要时间）。有的 App 第一次叫不到前台，过一秒再叫一次。
        var isFront = false, hasWindow = false
        for turn in 0..<25 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard actionGeneration == generation else { break }
            isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            hasWindow = await Self.inBackground { WindowReader.screenWindows().contains { $0.pid == pid && $0.layer == 0 && $0.frame.width >= 100 } }
            if isFront, hasWindow { break }
            if turn == 5, !isFront, GuideSession.shared.userIsQuiet {
                Task { _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration) }
            }
        }
        if !hasWindow, actionGeneration == generation {
            record(L("aiguide.log.open"), subject, client)
            return .text("opened. \(name) has no window on this desktop yet" + (isFront ? ". Press cmd+n to make one, or look again in a moment." : " and is not in front. Call open_app once more."))
        }
        return await finish("opened", L("aiguide.log.open"), subject, client, generation)
    }

    /// 签名证书已被吊销：一启动，macOS 就把它当有害软件移进废纸篓（2026-12-21 一个旧版 Codex 就是这样没的）。别的「不通过」不管。
    private nonisolated static func isRevoked(_ url: URL) -> Bool {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
        process.arguments = ["-a", "-vv", url.path]
        process.standardOutput = output
        process.standardError = output
        guard (try? process.run()) != nil else { return false }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 6, execute: watchdog)
        defer { watchdog.cancel() }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return text.contains("CERT_REVOKED")
    }

    private nonisolated static func installedApp(named wanted: String) -> URL? {
        let key = wanted.lowercased().replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards])
        let apps = LauncherAppProvider.buildIndex(directories: LauncherAppProvider.defaultDirectories, excludingBundleID: Bundle.main.bundleIdentifier)
            .map { (url: URL(fileURLWithPath: $0.path), title: $0.title.lowercased()) }
        return apps.first { $0.title == key || $0.url.deletingPathExtension().lastPathComponent.lowercased() == key }?.url
    }

    // MARK: - 给 run_steps 用

    func permitSteps(_ app: NSRunningApplication, bundleID: String, _ client: String, _ generation: Int) async throws {
        try await permit(Subject(pid: app.processIdentifier, bundleID: bundleID, app: Self.name(of: app), windowID: nil, item: nil, icon: app.icon), client, generation)
    }

    func stillRunning(_ client: String, _ generation: Int) throws { try stillGoing(client, generation) }

    /// Baobox 要退出了，左键还按着：松开，不然系统一直当它按着。
    func releaseMouse() {
        guard let point = heldAt else { return }
        heldAt = nil
        GuideInput.mouse(.leftMouseUp, at: point)
    }

    static func message(of error: Error) -> String {
        (error as? Stop)?.message ?? (error as? GuideArgumentError)?.message ?? "it failed"
    }

    // MARK: - 动手之前

    /// 动手前记下要读的那块的样子；读不了就当场说，不先动手。
    private func watch(_ region: GuideRegion?, _ subject: Subject, _ client: String, _ generation: Int) async throws -> RegionWatch? {
        guard let region else { return nil }
        let found = await watchRegion(region, pid: subject.pid, window: subject.windowID, remember: true)
        try stillGoing(client, generation)
        switch found {
        case .success(let watch): return watch
        case .failure(let error): throw Self.stop("Nothing was done. \(error.message)")
        }
    }

    private func subject(of id: GuideElementID, _ client: String) throws -> Subject {
        let (snapshot, item) = try item(id)
        guard mayLook(client, snapshot.bundleID) else { throw Self.stop("You may not look at \(snapshot.appName). Call look first to ask the user.") }
        guard item.element.place != .dock else { throw Self.stop("Use open_app to open an app.") }
        guard item.element.enabled else { throw Self.stop("\(id.text) is disabled right now.") }
        return Subject(pid: snapshot.pid, bundleID: snapshot.bundleID, app: snapshot.appName, windowID: snapshot.windowID, item: item,
                       icon: NSRunningApplication(processIdentifier: snapshot.pid)?.icon)
    }

    private func handle(_ subject: Subject) throws -> AXUIElement {
        guard let handle = subject.item?.handle else { throw Self.stop("target_gone: look again.") }
        return handle
    }

    /// 这个 App 能不能操作：不许的直接拒绝，没问过的问用户。
    private func permit(_ subject: Subject, _ client: String, _ generation: Int) async throws {
        let pid = subject.pid
        if pid != 0 { try await checkPage(subject) }
        try stillGoing(client, generation)
        guard grants.decision(client: client, bundleID: subject.bundleID) != .denied else {
            throw Self.stop("The user does not allow you to look at \(subject.app).")
        }
        switch actionGrants.decision(client: client, bundleID: subject.bundleID) {
        case .allowed:
            if isStopped(client, subject.bundleID) { try await askToResume(subject, client, generation) }
            return
        case .denied: throw Self.stop("The user does not allow you to operate \(subject.app). You can still use point. Do not ask again.")
        case .ask: break
        }
        let answer = await GuideConsentPanel.shared.ask(.act(app: subject.app), client: client, icon: subject.icon,
                                                        key: ["act", client, subject.bundleID].joined(separator: "\u{1F}")) { [weak self] answer in
            self?.recordActionAnswer(answer, client: client, bundleID: subject.bundleID, appName: subject.app)
        }
        try stillGoing(client, generation)
        switch answer {
        case .hour, .always, .once: return
        case .never: throw Self.stop("The user declined to let you operate \(subject.app). You can still use point. Do not ask again.")
        case nil: throw Self.stop("waiting_for_permission: the user has not answered yet. Tell them Baobox is asking, then call this again.")
        }
    }

    /// 用户刚叫停过：一直允许的 App 也先问一次，不然停了它马上又能接着动。
    private func askToResume(_ subject: Subject, _ client: String, _ generation: Int) async throws {
        let answer = await GuideConsentPanel.shared.ask(.resume(app: subject.app), client: client, icon: subject.icon,
                                                        key: ["resume", client].joined(separator: "\u{1F}")) { [weak self] answer in
            if answer == .once { self?.resumeActions(client: client) }
        }
        try stillGoing(client, generation)
        switch answer {
        case .once?: return
        case nil: throw Self.stop("waiting_for_permission: the user stopped you and has not said you may go on. Tell them Baobox is asking, then call this again.")
        default: throw Self.stop("The user stopped you and does not want you to go on. Ask them what to do instead.")
        }
    }

    /// 系统设置里换一页就可能进到不许动的那页：动手前都要看。
    private func checkPage(_ subject: Subject) async throws {
        let pid = subject.pid
        guard GuideActionPolicy.hasProtectedPages(subject.bundleID) else { return }
        let title = await Self.touching(pid) { WindowReader.focusedTitle(pid: pid) }
        if let refusal = GuideActionPolicy.appRefusal(bundleID: subject.bundleID, windowTitle: title) { throw Self.stop(refusal) }
    }

    /// 撤不回来的动作当场问一次。「允许」留两分钟：答晚了、或同意之后没做成，同样的动作再来时不用再问。
    /// `menu`：点的是菜单里的一项。
    private func check(_ verdict: GuideActionPolicy.Verdict, _ label: String, _ subject: Subject, _ client: String, _ generation: Int,
                       place extra: String = "", menu: MenuTarget? = nil) async throws {
        switch verdict {
        case .allowed: return
        case .forbidden(let reason): throw Self.stop(reason)
        case .confirm: break
        }
        // 带上位置：给这个「删除」的许可不能用到另一个「删除」上。
        let pid = subject.pid, path = menu == nil ? [] : menu?.path
        var place = "\(subject.windowID ?? 0) " + (subject.item.map { "\($0.element.frameCG)" } ?? subject.spot.map { "\($0)" } ?? "") + (menu?.key ?? extra)
        // 按键没有位置，菜单的位置不跟着内容变，认窗口标题：聊天 App 换了会话，标题就变了。
        if subject.item == nil || menu != nil { place += await Self.touching(pid) { Self.steadyTitle(pid) } ?? "" }
        let key = ["confirm", client, subject.bundleID, label, place].joined(separator: "\u{1F}")
        // 读标题的工夫用户可能叫停了：别再弹出来问。
        try stillGoing(client, generation)
        if let given = approvals[key], given.isValid(path: path, lastPress: GuideSession.shared.lastPress(in: given.pid)) {
            usedApproval = min(usedApproval ?? given.at, given.at)
            return
        }
        let answer = await GuideConsentPanel.shared.ask(.confirm(app: subject.app, action: label), client: client, icon: subject.icon, key: key) { [weak self] answer in
            guard answer == .once else { return }
            GuideSession.shared.listen(for: GuideApproval.lifetime)
            if let path { self?.approvals[key] = GuideApproval(client: client, pid: pid, path: path, at: Date()) }
        }
        try stillGoing(client, generation)
        switch answer {
        case .once?: usedApproval = usedApproval ?? Date()
        case nil: throw Self.stop("waiting_for_permission: the user has not answered yet. Tell them Baobox is asking, then call this again.")
        default: throw Self.stop("The user declined this action. Ask them what to do instead.")
        }
    }

    /// 元素此刻的样子；名字或类型和 `look` 时不一样就不动。
    private func liveElement(_ subject: Subject) async throws -> GuideElement {
        guard let item = subject.item else { throw Self.stop("target_gone: look again.") }
        let live = await Self.touching(subject.pid) { WindowReader.reread(item) }
        if live == nil, item.element.place == .openMenu { throw menuClosed }
        guard let live, live.role == item.element.role, live.name == item.element.name else {
            throw Self.stop("target_changed: the element is gone or is something else now. Look again.")
        }
        guard live.enabled else { throw Self.stop("The element is disabled right now.") }
        return live
    }

    /// 等用户停手，把窗口带到前面，圈住目标给用户看一眼，再确认一遍。返回目标露出来的部分（CG 坐标）。
    private func approach(_ subject: Subject, _ client: String, _ generation: Int) async throws -> CGRect {
        let pid = subject.pid
        guard let windowID = subject.windowID else { throw Self.stop("target_gone: look again.") }
        let item = subject.item
        let source: GuideOverlay.Source
        if let item {
            source = .element(item.handle, place: item.element.place, clip: item.clip)
        } else if let spot = subject.spot {
            source = .area(CGRect(x: spot.x - 12, y: spot.y - 12, width: 24, height: 24))
        } else {
            throw Self.stop("target_gone: look again.")
        }
        func sight() async -> GuideOverlay.Sight { await GuideOverlay.look(source, pid: subject.pid, windowID: windowID) }

        try await waitForUser(subject, client, generation)
        var now = await sight()
        let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == subject.pid
        var isClear = false
        if case .visible(let rect) = now, isFront {
            // 同一个 App 的另一扇窗也可能盖着它。
            isClear = await Self.touching(pid) { item.map { GuideInput.hits(rect.center, $0.handle) } ?? GuideInput.hits(rect.center, pid: pid, windowID: windowID) }
        }
        if !isClear, item?.element.place != .openMenu {
            try await bringForward(subject, client, generation)
            now = await sight()
        }
        if case .scrolledOff = now, let item {
            await Self.touching(subject.pid) { GuideInput.scrollToVisible(item.handle) }
            try? await Task.sleep(nanoseconds: 400_000_000)
            now = await sight()
        }
        let first = try rect(now, subject)
        GuideSession.shared.showRing(around: first)
        try? await Task.sleep(nanoseconds: 400_000_000)
        if item != nil { _ = try await liveElement(subject) }
        try await checkPage(subject)
        // 圈是 Baobox 自己的窗口：点自己的界面时别让它挡在前面。
        if subject.pid == Self.ownPID { GuideSession.shared.hideRing() }
        return try rect(await sight(), subject)
    }

    /// 点「允许」时菜单就收起了。说清楚怎么接着来：从头再来一遍的话，中间点了别的，又得问一次。按键打开的菜单留不住许可，得换成点开。
    private var menuClosed: Stop {
        Self.stop("target_gone: the menu is closed. " + (menuOrigin == nil ? "Open it with click, not with keys, then click the item."
            : "Open it again with the same click and nothing else in between, then click the item: if the user allowed it, that still counts."))
    }

    private func rect(_ sight: GuideOverlay.Sight, _ subject: Subject) throws -> CGRect {
        switch sight {
        case .visible(let rect): return rect
        case .scrolledOff: throw Self.stop("offscreen: scroll it into view first (use scroll on something in the same area), then look again.")
        case .covered, .dockHidden: throw Self.stop("not_visible: another window covers it. Look again.")
        case .windowHidden: throw Self.stop("not_visible: the window is not on the current desktop. Use open_app to bring \(subject.app) here, then look again.")
        case .gone: throw subject.item?.element.place == .openMenu ? menuClosed : Self.stop("target_gone: the element is no longer there. Look again.")
        }
    }

    private func waitForUser(_ subject: Subject, _ client: String, _ generation: Int) async throws {
        GuideOverlay.shared.clear()
        GuideSession.shared.begin(client: client, app: subject.app, pid: subject.pid)
        let quiet = await GuideSession.shared.waitUntilQuiet()
        try stillGoing(client, generation)
        guard quiet else { throw Self.stop("user_active: the user is using the mouse or keyboard, so nothing was done. Try again in a moment.") }
    }

    private func bringForward(_ subject: Subject, _ client: String, _ generation: Int) async throws {
        try await waitForUser(subject, client, generation)
        let pid = subject.pid, handle = subject.item?.handle
        func isFront() -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
        let windowID = subject.windowID
        if isFront(), handle == nil {
            guard let windowID else { return }
            if await Self.touching(pid, { WindowReader.frontWindow(pid: pid)?.id }) == windowID { return }
        }
        if pid == Self.ownPID { NSApp.activate(ignoringOtherApps: true) }
        await Self.touching(pid) { GuideInput.bringForward(pid: pid, window: handle.flatMap(WindowReader.window(of:)) ?? windowID.flatMap { WindowReader.handle(ofWindow: $0, pid: pid) }) }
        for _ in 0..<15 where !isFront() { try? await Task.sleep(nanoseconds: 100_000_000) }
        guard isFront() else { throw Self.stop("\(subject.app) could not be brought to the front. Use open_app, then look again.") }
        // 前台刚换，等窗口画完。
        try? await Task.sleep(nanoseconds: 200_000_000)
    }

    /// 期间没被停、没断开、没关开关。
    private func stillGoing(_ client: String, _ generation: Int) throws {
        guard isActive(client), Self.actionsEnabled else { throw Self.stop(Self.inactiveMessage) }
        guard actionGeneration == generation else {
            throw Self.stop("The user stopped you. Do not continue; ask them what they want.")
        }
    }

    /// 动手前的最后一道。
    private func ready(_ subject: Subject, _ client: String, _ generation: Int, needsFront: Bool = true) throws {
        try stillGoing(client, generation)
        actingPid = subject.pid
        guard actionGrants.decision(client: client, bundleID: subject.bundleID) == .allowed else { throw Self.stop("You may no longer operate \(subject.app).") }
        guard !ScreenLock.isLocked, !GuideConsentPanel.shared.isAsking else { throw Self.stop("The screen is locked or Baobox is asking the user something. Try again later.") }
        // 点完「允许」又自己在这个 App 里动了手：可能换了一条，不能照旧做下去。
        if let usedApproval, let press = GuideSession.shared.lastPress(in: subject.pid), press > usedApproval {
            throw Self.stop("user_active: the user did something in \(subject.app) after allowing this, so Baobox stopped: it may not be what they allowed any more. Look again before you go on; the user will be asked again.")
        }
        guard needsFront else { return }
        guard GuideSession.shared.userIsQuiet else {
            throw Self.stop("user_active: the user is using the mouse or keyboard, so nothing was done. Try again in a moment.")
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == subject.pid else {
            throw Self.stop("\(subject.app) is no longer in front. Look again.")
        }
    }

    // MARK: - 做完

    /// 在地址栏里按了回车：页面多半要换，换之前读到的都是旧的。
    private struct LeavingPage { let address: String? }

    private static let pageLog = Logger(subsystem: "com.baobox.app", category: "aiguide")

    private func leavingPage(_ subject: Subject) async -> LeavingPage? {
        let pid = subject.pid, isBrowser = TextInsertionPolicy.isBrowser(bundleID: subject.bundleID)
        return await Self.touching(pid) {
            guard let field = WindowReader.focusedField(pid: pid), TextInsertionPolicy.textRoles.contains(field.role),
                  !WindowReader.focusIsInWeb(pid: pid) else { return nil }
            if let page = WindowReader.page(pid: pid) { return LeavingPage(address: page.address) }
            // 浏览器此刻没有网页（Safari 的起始页是原生界面）：等网页出现。
            return isBrowser ? LeavingPage(address: nil) : nil
        }
    }

    /// 等到页面换了、加载完了（最多 `limit` 秒）。没等到就返回要告诉 AI 的话。
    private func waitForPage(_ subject: Subject, leaving: LeavingPage?, _ client: String, _ generation: Int) async throws -> String? {
        let pid = subject.pid, start = Date()
        var hasLeft = leaving == nil, lastState = ""
        while true {
            let page = await Self.touching(pid) { WindowReader.page(pid: pid) }
            try stillGoing(client, generation)
            if page == nil, leaving == nil { return nil }
            let isLoading = page?.isLoading ?? false
            // 只认网页自己的地址变没变：地址栏的字、「正在加载」在旧页面上就会变。
            if let page, page.address != leaving?.address { hasLeft = true }
            let state = "left \(hasLeft) loading \(isLoading)"
            if leaving != nil, state != lastState {
                Self.pageLog.notice("page after return: \(state, privacy: .public) at \(Date().timeIntervalSince(start), format: .fixed(precision: 1))s")
                lastState = state
            }
            if hasLeft, !isLoading { return nil }
            guard Date().timeIntervalSince(start) < (leaving == nil ? 4 : 8) else {
                return hasLeft ? "The page is still loading, so this may be incomplete. Look again in a moment."
                    : "The page has not changed yet. It may still be loading: this is the old page. Look again before you do anything else."
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    /// 窗口在变（进出全屏时，最前面的会是过渡用的空窗口）：等它定下来，最多 4 秒。返回还没定下来时该读的那扇：AI 之前读的。
    private func waitForWindow(_ subject: Subject, _ client: String) async -> Int? {
        let pid = subject.pid
        var last: (id: Int, frame: CGRect)?
        for turn in 0..<16 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            let now = await Self.touching(pid) { WindowReader.frontState(pid: pid) }
            if turn > 0, now?.isPassing != true, now?.id == last?.id, now?.frame == last?.frame { return nil }
            last = now.map { ($0.id, $0.frame) }
        }
        guard let known = lastRead(pid: pid, client: client) else { return nil }
        return await Self.inBackground { WindowReader.screenWindows().contains { $0.id == known } } ? known : nil
    }

    private func record(_ label: String, _ subject: Subject, _ client: String) {
        actionLog.insert(LogEntry(client: client, app: subject.app, text: label), at: 0)
        if actionLog.count > 50 { actionLog.removeLast(actionLog.count - 50) }
    }

    /// 许可只管眼前这一下：用掉了、或做了别的动作，都作废。`reopening`：打开菜单点的那几下。
    private func dropApprovals(_ pid: pid_t, _ client: String, reopening clicks: [String] = []) {
        approvals = approvals.filter { $0.value.survives(clicks: clicks, client: client, pid: pid) }
        settledInput = GuideInput.count
    }

    /// 记一笔，等界面变完，带上新的清单。
    static let allowedNote = " (the user allowed it)"

    private func finish(_ outcome: String, _ label: String, _ subject: Subject, _ client: String, _ generation: Int,
                        menu: MenuOrigin? = nil, leaving: LeavingPage? = nil, watch: RegionWatch? = nil) async -> MCPToolResult {
        record(label, subject, client)
        // 弹窗 AI 看不到：说一声用户同意过，免得它再问一遍、或以为没问。
        let outcome = usedApproval == nil ? outcome : outcome + Self.allowedNote
        dropApprovals(subject.pid, client, reopening: menu?.path ?? [])
        menuOrigin = menu
        menuOrigin?.openedAt = Date()
        usedApproval = nil
        GuideSession.shared.hideRing()
        var note: String?, window: Int?
        do {
            try stillGoing(client, generation)
            GuideSession.shared.begin(client: client, app: subject.app, pid: subject.pid)
            if let watch, leaving == nil {
                let text = await readRegion(watch, settle: true)
                try stillGoing(client, generation)
                guard mayLook(client, subject.bundleID) else { return Self.inactive }
                if await Self.inBackground({ Self.isInPlace(watch) }) { return .text("\(outcome). \(text)") }
                // 窗口关了、挪了、换了大小：那块已经不是原来的，照常读整扇。
            }
            window = await waitForWindow(subject, client)
            // 点了链接、按了回车：等网页加载完再读。
            note = try await waitForPage(subject, leaving: leaving, client, generation)
            try stillGoing(client, generation)
            // 一串步骤的中间不用整扇读回去，最后一起说。
            if isRunningSteps { return .text(outcome + (note.map { ". " + $0 } ?? "")) }
        } catch {
            return .error("\(outcome), but then: \((error as? Stop)?.message ?? "stopped")")
        }
        guard let app = NSRunningApplication(processIdentifier: subject.pid), !app.isTerminated else { return .text("\(outcome). \(subject.app) is no longer running.") }
        func readText() async -> String {
            await read(app, bundleID: subject.bundleID, LookArguments(window.map { ["window": $0] } ?? [:]), client: client, afterAction: true).content.first?["text"] as? String ?? ""
        }
        var text = await readText()
        if text.hasPrefix(GuideText.nothingChanged) {
            // 有的界面反应慢半拍。
            try? await Task.sleep(nanoseconds: 600_000_000)
            text = await readText()
        }
        return .text("\(outcome). " + (note.map { $0 + "\n" } ?? "") + text)
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
