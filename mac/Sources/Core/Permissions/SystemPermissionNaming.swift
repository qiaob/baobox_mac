import Foundation

/// 系统设置里「让 App 控制别的 App」这项授权（代码里一直叫辅助功能）在各版本 macOS 上的样子。
///
/// 名字换了两次，27.3 起连授权步骤都不一样；另有一项「无障碍」只给辅助技术类 App，用户加不进去。
/// 见 docs/permissions/DESIGN.md。
enum AccessibilityPermissionEra: Equatable {
    /// 26 及更早：辅助功能。
    case accessibility
    /// 27.0–27.2：设备控制和数据访问。
    case deviceControl
    /// 27.3 起：系统与 App 保护覆盖，要用户自己点「+」添加。
    case protectionOverride

    init(_ version: OperatingSystemVersion) {
        switch (version.majorVersion, version.minorVersion) {
        case (...26, _): self = .accessibility
        case (27, ...2): self = .deviceControl
        default: self = .protectionOverride
        }
    }
}

/// 授权请求从哪来。
enum AccessibilityRequestSource {
    /// 用功能时发现没授权（快捷键、菜单动作）。
    case passive
    /// 用户点了授权按钮。
    case button
    /// 用户点了授权按钮，且这里一向同时打开系统设置。
    case buttonOpeningSettings
}

/// 一次授权请求要做的事。
struct AccessibilityRequestPlan: Equatable {
    /// 调系统的授权请求（弹窗；27.3 起主要是登记「请求过」，每次启动一次就够）。
    var promptsSystem: Bool
    var opensSettings: Bool
    var showsGuide: Bool

    init(source: AccessibilityRequestSource, era: AccessibilityPermissionEra, promptedBefore: Bool) {
        if era == .protectionOverride {
            promptsSystem = !promptedBefore
            opensSettings = source != .passive
            showsGuide = true
            return
        }
        promptsSystem = true
        showsGuide = false
        switch source {
        case .passive: opensSettings = false
        // 系统弹窗自带「打开系统设置」；已经弹过的话它可能不再出现，按钮就像没反应，直接打开设置。
        case .button: opensSettings = promptedBefore
        case .buttonOpeningSettings: opensSettings = true
        }
    }
}
