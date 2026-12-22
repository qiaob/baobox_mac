import AppKit

/// App 入口：纯 AppKit，不用 SwiftUI 的 `App`。
///
/// 以前这里是 SwiftUI `App` + 一个占位的 `Settings` 场景。那样主菜单归 SwiftUI 管，它会在运行中重建主菜单，把
/// `AppDelegate.installMainMenu` 装的那份换成「Baobox / 显示 / 窗口 / 帮助」—— 里面没有「编辑」，
/// 输入框的 ⌘X / ⌘C / ⌘V / ⌘A / ⌘Z 跟着失灵（只剩右键菜单能粘贴）。
/// 2026-12-07 在 macOS 27.2 上实测：调试器读运行中的 App，主菜单已是 SwiftUI 那份。探针里能稳定触发的一种
/// 情况是 App 当了半秒以上的普通 App（`.regular`）再切回菜单栏 App；`DesktopSpaceWindow` 那种同一拍里切过去
/// 又切回来的不触发，真实 App 里具体是哪一步触发的没查到。同样的步骤，SwiftUI 入口的探针菜单被换、密码框
/// 粘不进去，纯 AppKit 入口的探针菜单一直在、粘贴正常。
///
/// 「编辑」菜单常驻的一个后果：它的「撤销 ⌘Z / 重做 ⇧⌘Z」会先于视图的 `keyDown` 拿到按键（菜单项是灰的也一样）。
/// 自己处理 ⌘Z 的视图要在 `performKeyEquivalent` 里拦（`CaptureOverlayView`、`ScreenDrawView`）。
///
/// 纯 AppKit 入口下没有东西会替我们管主菜单。SwiftUI 视图照旧经 `NSHostingController` / `NSHostingView` 用，
/// 不依赖 SwiftUI 的 App 生命周期（设置窗口本来就是 `SettingsWindowController` 自己持有的）。
@main
enum BaoboxMain {
    /// `NSApplication.delegate` 是弱引用，这里拿住。
    @MainActor private static var delegate: AppDelegate?

    @MainActor
    static func main() {
        TextRecognizerHelper.runIfAsked()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        Self.delegate = delegate
        app.delegate = delegate
        app.run()
    }
}
