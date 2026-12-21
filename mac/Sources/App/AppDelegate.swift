import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 当前实例。要拿注册表就用这个。
    /// （入口还是 SwiftUI `App` + @NSApplicationDelegateAdaptor 的时候，`NSApp.delegate` 是 SwiftUI 自己的转发对象，
    /// `NSApp.delegate as? AppDelegate` 永远是 nil，宠物环形菜单的工具捷径与「设置」因此失灵过；
    /// 现在入口是纯 AppKit 的 `BaoboxMain`，照旧走这个静态引用。）
    private(set) static weak var shared: AppDelegate?

    let registry = ToolRegistry()
    /// 菜单栏管理要用它挪 Baobox 图标、在鼠标位置弹菜单。
    private(set) var statusItemController: StatusItemController?

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        // 上次崩溃 / 被强杀留下的本地模型推理进程：现在就结束，不等用到那个模型（#187）。
        OfflineTranslator.terminateStaleServers()

        // 快速入口是总入口，排第一（菜单顺序 = 注册顺序）；它的命令表从注册表里收，所以把注册表交给它。
        registry.register(LauncherTool(registry: registry))
        registry.register(ScreenshotTool())
        registry.register(ClipboardTool())
        registry.register(CaffeinateTool())
        registry.register(FocusHealthTool())
        registry.register(WindowManagerTool())
        registry.register(MenuBarManagerTool())
        registry.register(CodingAssistantsTool())
        registry.register(NetworkToolsModule())
        registry.register(KeyboardNavTool())
        registry.register(AIGuideTool())
        // 会议也是字幕与同传的入口：实时翻译的独立入口已删（#106），菜单、设置、快捷键都在会议里。
        // 会议经 MeetingEngine 协议驱动字幕与同传的引擎，两边只在下面的 `AppDelegate.meetingEngine` 接上。
        registry.register(MeetingTool())
        registry.register(SelectionTranslateTool())
        registry.register(DictationTool())
        registry.register(PhoneTransferTool())
        registry.register(DesktopPetTool())
        registry.activateAll()
        // 开了「开机自启」的本地模型：现在拉起来并常驻（docs/local-models/DESIGN.md §4）。
        LocalModels.startAutostartModels()

        statusItemController = StatusItemController(registry: registry)
        // 全局热键触发前先收起状态栏菜单：修复「菜单打开时按快捷键，动作被推迟/与菜单并存」。
        HotkeyCenter.shared.onWillFireAction = { [weak self] in
            self?.statusItemController?.dismissMenu()
        }
        // 菜单打开期（经 CGEventTap）触发时，收起菜单**之前**先抓「含菜单整屏」快照，供截图冻结模式用
        // ——这样菜单打开时按截图快捷键，能截到菜单本身。
        HotkeyCenter.shared.onBeforeFire = {
            ScreenMenuSnapshot.captureAllScreens()
        }

        OnboardingController.shared.showIfNeeded()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// 退出前让各模块收尾：刷新未落盘数据、释放电源管理断言等。
    /// 框架不认识具体工具，统一走 `ToolModule.willTerminate()`。
    func applicationWillTerminate(_ notification: Notification) {
        for tool in registry.tools {
            tool.willTerminate()
        }
        // 本地模型的推理进程（含「AI」页里装的大模型）一并结束，不留在后台占内存。
        OfflineTranslator.shutdownAll()
    }

    /// 构建最小主菜单。
    ///
    /// LSUIElement 应用默认没有主菜单，而 ⌘X/⌘C/⌘V/⌘A/⌘Z 这些标准编辑命令依赖主菜单
    /// Edit 项的 key equivalent —— 不建的话，设置页的文件名模板输入框、剪贴板面板的搜索框
    /// 都无法复制粘贴。菜单本身在 LSUIElement 下不可见，只作为 key equivalent 的挂载点。
    ///
    /// 这份菜单能一直留着，靠的是入口不用 SwiftUI 的 `App`（见 `BaoboxMain`）：SwiftUI 管主菜单时会把它换掉。
    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("app.menu.quit"),
                        action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: L("app.editMenu.title"))
        // undo:/redo: 由 NSUndoManager 在响应者链上提供，Swift 侧没有可见声明，
        // 只能用字符串 selector；其余四项限定到 NSText 以消除与 NSObject.copy() 的歧义。
        editMenu.addItem(withTitle: L("app.editMenu.undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: L("app.editMenu.redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L("app.editMenu.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("app.editMenu.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L("app.editMenu.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("app.editMenu.selectAll"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }
}

extension AppDelegate {
    /// 会议的引擎 = 字幕与同传的引擎包一层（docs/meeting/ENGINE.md §4.6）。整个 App 只有这里同时认识会议和字幕与同传；
    /// 会议经 `MeetingSessionController.shared.engine` 拿它，没有第二条路。会议库（自由听译的记录写进去）也在这里
    /// 作为构造参数交给引擎，取代原来会议模块 activate 时给引擎的可变静态赋值。
    /// 第一次用到时建好、之后不变，与注册 / activate 的顺序无关。
    static let meetingEngine: MeetingEngine =
        LiveTranslateMeetingEngine(controller: .shared, recordLibrary: MeetingStore.shared)
}
