import AppKit
import Combine
import SwiftUI

/// macOS 27.3 起的授权步骤小窗：那里要用户自己点「+」把 App 加进去，系统弹窗帮不上忙。
/// 浮动、不抢前台，和系统设置并排看着做。见 docs/permissions/DESIGN.md §2。
@MainActor
final class AccessibilityGuideWindow: NSObject, NSWindowDelegate {
    static let shared = AccessibilityGuideWindow()

    private var panel: NSPanel?

    private override init() {}

    func show() {
        if let panel {
            panel.orderFrontRegardless()
            return
        }
        let hosting = NSHostingController(rootView: AccessibilityGuideView { [weak self] in self?.panel?.close() })
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentViewController = hosting
        panel.title = L("permission.guide.windowTitle")
        panel.level = .floating
        panel.hidesOnDeactivate = false
        // 打开系统设置常常会切到另一个桌面（或从全屏 App 切出去），小窗要跟着走。
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.setContentSize(hosting.view.fittingSize)
        // 靠右上：系统设置多半在屏幕中间。
        if let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: area.maxX - panel.frame.width - 24, y: area.maxY - 24))
        }
        self.panel = panel
        panel.orderFrontRegardless()
    }

    /// 关掉就整个丢弃：每秒一次的授权轮询跟着停，下次打开从当时的授权状态开始。
    func windowWillClose(_ notification: Notification) {
        panel?.contentViewController = nil
        panel = nil
    }
}

struct AccessibilityGuideView: View {
    var onClose: () -> Void

    @State private var granted = Permissions.hasAccessibility
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if granted {
                Label("permission.guide.done", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.headline)
                HStack {
                    Spacer()
                    Button("permission.guide.close", action: onClose)
                        .buttonStyle(.borderedProminent)
                }
            } else {
                Text(verbatim: Permissions.privacyPath(Permissions.accessibilityName))
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 10) {
                    step(1, "permission.guide.step1")
                    step(2, "permission.guide.step2")
                    step(3, "permission.guide.step3 \(Permissions.accessibilityName)")
                }
                Text("permission.guide.restartHint")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("permission.guide.restart") { Permissions.restartApp() }
                    Spacer()
                    Button("onboarding.openSettings") { Permissions.openSystemSettings(pane: .accessibility) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(width: 380)
        .onReceive(timer) { _ in granted = Permissions.hasAccessibility }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "\(number)")
                .font(.callout.bold().monospacedDigit())
                .foregroundStyle(.secondary)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
