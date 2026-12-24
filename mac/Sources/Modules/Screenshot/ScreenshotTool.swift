import AppKit
import SwiftUI

/// 截图工具模块壳。
@MainActor
final class ScreenshotTool: ToolModule {
    let id = "screenshot"
    let name = L("screenshot.name")
    let symbolName = "viewfinder"

    private let captureController = CaptureController()

    func willTerminate() {
        ScreenshotHistoryStore.shared.flushPendingSave()
    }

    func submenuItems() -> [NSMenuItem] {
        let start = ClosureMenuItem(title: L("screenshot.menu.start"), hotkeyID: "screenshot.capture") { [weak self] in
            self?.captureController.begin()
        }
        let recordTitle = RecordingController.shared.isRecording
            ? L("screenshot.menu.stopRecord") : L("screenshot.menu.record")
        let record = ClosureMenuItem(title: recordTitle, hotkeyID: "screenshot.record") { [weak self] in
            self?.toggleRecording()
        }
        let ocr = ClosureMenuItem(title: L("screenshot.menu.ocr"), hotkeyID: "screenshot.ocr") { [weak self] in
            self?.captureController.beginTextRecognition()
        }
        let drawTitle = ScreenDrawController.shared.isRunning
            ? L("screendraw.menu.stop") : L("screendraw.menu.begin")
        let draw = ClosureMenuItem(title: drawTitle, hotkeyID: ScreenDrawTool.hotkeyID) {
            ScreenDrawController.shared.toggle()
        }
        var items: [NSMenuItem] = [start, record, ocr, draw]
        // 长截屏进行中：控制条可能被用户拖到别处或挡住，菜单里留一个出口。
        if ScrollingCaptureController.shared.isRunning {
            items.append(ClosureMenuItem(title: L("screenshot.menu.finishLongCapture")) {
                ScrollingCaptureController.shared.finish()
            })
        }
        if RecordingController.shared.isRecording {
            let pauseTitle = RecordingController.shared.isPaused
                ? L("screenshot.record.hud.resume") : L("screenshot.record.hud.pause")
            items.append(ClosureMenuItem(title: pauseTitle) {
                RecordingController.shared.togglePause()
            })
        }
        items.append(historyMenuItem())
        items.append(pinsMenuItem())
        return items
    }

    func hotkeys() -> [HotkeyDefinition] {
        [
            HotkeyDefinition(
                id: "screenshot.capture",
                title: L("screenshot.hotkey.title"),
                subtitle: L("screenshot.hotkey.subtitle"),
                defaultCombo: KeyCombo(keyCode: 0x13, carbonModifiers: KeyCombo.cmd | KeyCombo.shift) // ⌘⇧2
            ) { [weak self] in
                self?.captureController.begin()
            },
            HotkeyDefinition(
                id: "screenshot.ocr",
                title: L("screenshot.menu.ocr"),
                subtitle: L("screenshot.ocr.hotkey.subtitle"),
                // 出厂不绑定（易冲突组合的一贯做法），用户在快捷键页自行设置。
                defaultCombo: nil
            ) { [weak self] in
                self?.captureController.beginTextRecognition()
            },
            HotkeyDefinition(
                id: "screenshot.record",
                title: L("screenshot.menu.record"),
                subtitle: L("screenshot.record.hotkey.subtitle"),
                defaultCombo: KeyCombo(keyCode: 0x0F, carbonModifiers: KeyCombo.control | KeyCombo.shift), // ⌃⇧R
                action: { [weak self] in self?.toggleRecording() },
                // 同一个动作录制中 = 停止：环形菜单这时写「停止录屏」。
                stateTitle: { RecordingController.shared.isRecording ? L("screenshot.menu.stopRecord") : nil }
            ),
            HotkeyDefinition(
                id: ScreenDrawTool.hotkeyID,
                title: L("screendraw.hotkey.title"),
                subtitle: L("screendraw.hotkey.subtitle"),
                defaultCombo: nil,
                action: { ScreenDrawController.shared.toggle() },
                // 穿透态下宠物点得到：环形菜单开着时写「关闭画笔」。
                stateTitle: { ScreenDrawController.shared.isRunning ? L("screendraw.action.stop") : nil }
            ),
        ]
    }

    /// 同一快捷键：未录制 → 唤起选区；录制中 → 停止。
    private func toggleRecording() {
        if RecordingController.shared.isRecording {
            RecordingController.shared.stopFromUser()
        } else {
            captureController.beginRecording()
        }
    }

    /// 快速入口的图片动作（docs/launcher/TECH_DESIGN.md §5.5）：输入里挂着图片（贴进来、拖进来、剪贴板历史里的图片），
    /// 或输入是一个图片文件的路径时出。都调现成的能力、不改它们的行为：取字走取字结果窗（照「识别后直接复制」设置）、
    /// 钉在屏幕上同贴图、预览开预览窗（不记截图历史、不自动存盘）、保存成文件照截图的保存位置和文件名模板。
    /// 档位：取字 10、钉在屏幕上 20、预览 30、保存成文件 40。没有单独的「标注」：标注只在截图选区里，没有能对任意图片用的入口。
    func launcherCommands() -> [LauncherCommand] {
        [
            .imageAction(id: "screenshot.image.ocr", title: L("screenshot.launcher.ocr"), symbolName: "text.viewfinder",
                         keywords: ["OCR"], suggestion: LauncherSuggestionTraits(priority: 10)) { image in
                Self.decodeForLauncher(image) { OCRResultWindow.present(image: $0) }
            },
            .imageAction(id: "screenshot.image.pin", title: L("screenshot.launcher.pin"), symbolName: "pin",
                         suggestion: LauncherSuggestionTraits(priority: 20)) { image in
                Self.decodeForLauncher(image) { Self.pinCentered($0) }
            },
            .imageAction(id: "screenshot.image.preview", title: L("screenshot.launcher.preview"), symbolName: "eye",
                         suggestion: LauncherSuggestionTraits(priority: 30)) { image in
                Self.decodeForLauncher(image) {
                    ScreenshotResultHandler.presentPreviewOnly(image: $0, title: L("screenshot.launcher.previewTitle"))
                }
            },
            .imageAction(id: "screenshot.image.save", title: L("screenshot.launcher.save"), symbolName: "square.and.arrow.down",
                         suggestion: LauncherSuggestionTraits(priority: 40)) { image in
                ScreenshotResultHandler.saveFromLauncher(image)
            },
        ]
    }

    /// 快速入口交来的图在后台解码（太大的缩到 4000 万像素以内，`LauncherImageLoader`），回主线程再交给 `body`；
    /// 读不出来（文件刚被删了、格式不认识）回执一句。
    private static func decodeForLauncher(_ image: LauncherImage, then body: @escaping @MainActor (CGImage) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let decoded = LauncherImageLoader.cgImage(image)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let decoded else {
                        NotifyCenter.shared.post(Notice(source: "screenshot", level: .ambient,
                                                        title: L("screenshot.launcher.unreadable"),
                                                        icon: "photo", isUserFeedback: true))
                        return
                    }
                    body(decoded)
                }
            }
        }
    }

    func settingsTab() -> AnyView {
        AnyView(ScreenshotSettingsView())
    }

    func activate() {
        // 截图无需常驻后台服务；快捷键由框架统一注册。
    }

    // MARK: - 截图历史菜单

    private func historyMenuItem() -> NSMenuItem {
        let parent = NSMenuItem(title: L("screenshot.menu.history"), action: nil, keyEquivalent: "")
        let menu = NSMenu()
        menu.autoenablesItems = true

        let store = ScreenshotHistoryStore.shared
        if store.entries.isEmpty {
            menu.addItem(NSMenuItem(title: L("screenshot.history.empty"), action: nil, keyEquivalent: ""))
        } else {
            for entry in store.entries.prefix(10) {
                let item = NSMenuItem(title: Self.timeTitle(entry.createdAt), action: nil, keyEquivalent: "")
                item.image = store.thumbnail(for: entry)

                let actions = NSMenu()
                actions.autoenablesItems = true
                actions.addItem(ClosureMenuItem(title: L("pin.menu.copy")) {
                    guard let cg = ScreenshotHistoryStore.shared.cgImage(for: entry) else { return }
                    ScreenshotResultHandler.copy(image: cg)
                })
                actions.addItem(ClosureMenuItem(title: L("screenshot.history.pin")) {
                    guard let cg = ScreenshotHistoryStore.shared.cgImage(for: entry) else { return }
                    Self.pinCentered(cg)
                })
                actions.addItem(ClosureMenuItem(title: L("pin.menu.recognizeText")) {
                    guard let cg = ScreenshotHistoryStore.shared.cgImage(for: entry) else { return }
                    OCRResultWindow.present(image: cg)
                })
                actions.addItem(ClosureMenuItem(title: L("pin.menu.save")) {
                    Self.saveEntry(entry)
                })
                actions.addItem(.separator())
                actions.addItem(ClosureMenuItem(title: L("common.delete")) {
                    ScreenshotHistoryStore.shared.delete(entry)
                })
                item.submenu = actions
                menu.addItem(item)
            }
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: L("common.clearHistory")) {
                ScreenshotHistoryStore.shared.clearAll()
            })
        }
        parent.submenu = menu
        return parent
    }

    private static func timeTitle(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.setLocalizedDateFormatFromTemplate("MdHHmm")
        return formatter.string(from: date)
    }

    private static func saveEntry(_ entry: ScreenshotHistoryStore.Entry) {
        // 历史里存的本来就是 PNG 原图数据，直接搬运落盘。旧实现绕一圈
        // NSImage → TIFF → rep → PNG：tiffRepresentation 的栅格化与当前设备分辨率相关，
        // 混合 DPI 时会把 Retina 原图降采样再存出，图就这么糊掉的。
        let source = ScreenshotHistoryStore.dir.appendingPathComponent(entry.filename)
        guard let png = try? Data(contentsOf: source) else { return }

        // 文件名沿用截图模板，但用条目自身的时间戳（不是保存时刻）。
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.dateFormat = ScreenshotSettings.filenameTemplate
        var base = formatter.string(from: entry.createdAt)
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = "screenshot" }

        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.directoryURL = ScreenshotSettings.saveDirectoryURL
        panel.nameFieldStringValue = base + ".png"
        if panel.runModal() == .OK, let url = panel.url {
            ScreenshotResultHandler.write(png: png, toChosen: url)
        }
    }

    // MARK: - 贴图菜单

    private func pinsMenuItem() -> NSMenuItem {
        let parent = NSMenuItem(title: L("screenshot.menu.pins"), action: nil, keyEquivalent: "")
        let menu = NSMenu()
        menu.autoenablesItems = true
        menu.addItem(ClosureMenuItem(title: L("screenshot.menu.pinFromClipboard")) { [weak self] in
            self?.pinFromClipboard()
        })
        menu.addItem(ClosureMenuItem(title: L("screenshot.menu.closeAllPins")) {
            PinnedImageWindow.closeAll()
        })
        parent.submenu = menu
        return parent
    }

    private func pinFromClipboard() {
        guard let images = NSPasteboard.general.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
              let image = images.first,
              image.size.width > 0, image.size.height > 0 else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = L("screenshot.pins.noImage.title")
            alert.informativeText = L("screenshot.pins.noImage.message")
            alert.runModal()
            return
        }
        // 取像素最大的 bitmap representation 的 cgImage，不用 cgImage(forProposedRect:)：
        // 剪贴板里的图若带 144 DPI（系统截图等），image.size 只有像素的一半（点），
        // 按它提图会拿到半分辨率版本，贴出来发糊。无 bitmap rep（PDF 等矢量内容）时
        // 才回退旧提法。
        let cg: CGImage?
        if let rep = image.representations.compactMap({ $0 as? NSBitmapImageRep })
            .max(by: { $0.pixelsWide < $1.pixelsWide }) {
            cg = rep.cgImage
        } else {
            var rect = NSRect(origin: .zero, size: image.size)
            cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        guard let cg else { return }
        Self.pinCentered(cg)
    }

    /// 把图像按点尺寸钉在鼠标所在屏中央（超屏时等比缩到可见区域 80%）。长截屏预览的「贴图」也走这。
    static func pinCentered(_ cg: CGImage) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame
        let scale = screen.backingScaleFactor

        var size = NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale)
        let fit = min(visible.width * 0.8 / size.width, visible.height * 0.8 / size.height, 1)
        size = NSSize(width: max(40, size.width * fit), height: max(40, size.height * fit))

        let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
        PinnedImageWindow.pin(image: cg, at: NSRect(origin: origin, size: size))
    }
}
