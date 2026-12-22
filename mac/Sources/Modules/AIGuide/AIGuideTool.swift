import AppKit
import SwiftUI

/// AI 操作电脑（docs/ai-guide/DESIGN.md）：本地 MCP 服务，让任何支持 MCP 的 AI 看窗口、在屏幕上圈出该点哪里；另开「允许操作」后还能替用户点、打字（ACTIONS.md）。
@MainActor
final class AIGuideTool: ToolModule {
    let id = "aiguide"
    let name = L("aiguide.name")
    let symbolName = "hand.point.up.left"

    func submenuItems() -> [NSMenuItem] {
        let server = AIGuideServer.shared
        let look = ClosureMenuItem(title: L("aiguide.menu.enabled")) { server.setEnabled(!server.isRunning) }
        look.state = server.isRunning ? .on : .off
        var items: [NSMenuItem] = [look]
        // 看都不让看，就谈不上操作：置灰，开关本身的状态照旧显示。
        let act: NSMenuItem = server.isRunning
            ? ClosureMenuItem(title: L("aiguide.settings.actions")) { AIGuideService.shared.setActionsEnabled(!AIGuideService.actionsEnabled) }
            : NSMenuItem(title: L("aiguide.settings.actions"), action: nil, keyEquivalent: "")
        act.state = AIGuideService.actionsEnabled ? .on : .off
        items.append(act)
        if GuideOverlay.shared.isShowing {
            items.append(ClosureMenuItem(title: L("aiguide.menu.clear")) { GuideOverlay.shared.clear() })
        }
        return items
    }

    /// `open_app` 打开 Baobox 自己时用：菜单栏 App 没有主窗口。
    static func openSettings() {
        guard let registry = AppDelegate.shared?.registry else { return }
        SettingsWindowController.shared.show(registry: registry, tab: nil)
    }

    func hotkeys() -> [HotkeyDefinition] { [] }

    func settingsTab() -> AnyView { AnyView(AIGuideSettingsView()) }

    func activate() { AIGuideServer.shared.startIfEnabled() }

    func willTerminate() {
        AIGuideService.shared.releaseMouse()
        AIGuideServer.shared.stop()
    }
}
