# 权限的名字与授权引导（按系统版本）

2026-12-21。起因：macOS 27 给「辅助功能」授权改了名，27.3 又改了授权步骤，Baobox 里还写着老名字、按钮只会弹系统窗。

## 1. 系统这边的变化

| 系统 | 系统设置里的名字（中 / 英） | 怎么授权 |
|---|---|---|
| ≤ 26 | 辅助功能 / Accessibility | 系统弹窗 → 打开开关 |
| 27.0–27.2 | 设备控制和数据访问 / Device Control and Data Access | 同上 |
| ≥ 27.3 | 系统与 App 保护覆盖 / System & App Protection Override | 自己点「+」加 App →「绕过系统保护」→ 确认几条警告 → 输入密码 |

- 27.3 的「隐私与安全」里另有一项「无障碍 / Accessibility」，只给带辅助技术 entitlement 的 App，用户加不进去 —— 不能把人指到那儿。
- 「隐私与安全性」在 27 的简体中文里是「隐私与安全」；「屏幕录制」从 15 起叫「录屏与系统录音 / Screen & System Audio Recording」。
- 系统设置里那个「辅助功能」**页面**（下载音色的地方）在 27 的简体中文里叫「无障碍」，和授权是两回事。
- 升级到 27.3 时，已有的授权继续有效。

依据：27.0–27.2 的名字读自 27.2.1 的 `SecurityPrivacyExtension.appex` 与 `AccessibilitySettingsExtension.appex` 文案表；
27.3 的来自[苹果支持](https://support.apple.com/zh-cn/149699)、[苹果开发者新闻](https://developer.apple.com/cn/news/?id=oqng0zjk)
与开发者实测（[Many Tricks](https://manytricks.com/blog/?p=6769)、[TidBITS](https://tidbits.com/2026/12/08/macos-27-3-makes-powerful-app-permissions-scarier-and-more-confusing/)、[Appish](https://appish.app/blog/system-app-protection-override-mac)）。

## 2. 做法

- `Core/Permissions/SystemPermissionNaming.swift`（纯 Foundation，进 `BaoboxTests`）：由系统版本得出「哪一代名字」，以及一次授权请求该做什么。
- `Permissions.accessibilityName / screenRecordingName / privacyPath(_:)` 是**唯一**给出名字和路径的地方。文案里不写死名字，用 `%@` 传进去；能不提名字的就不提。
- 跳转链接不分版本：`x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`。27.2.1 实测进到子页（错误的锚点只停在首页）。

### 授权请求 `Permissions.requestAccessibility(_:)`

| 从哪来 | ≤ 27.2 | ≥ 27.3 |
|---|---|---|
| `.passive` 按快捷键时发现没授权 | 系统弹窗 | 步骤小窗 |
| `.button` 点授权按钮 | 系统弹窗；本次启动已经弹过就直接打开系统设置（系统弹窗可能不再出现） | 打开系统设置 + 步骤小窗 |
| `.buttonOpeningSettings` 点授权按钮（原来就同时打开设置的那几处） | 系统弹窗 + 打开系统设置 | 同上 |

「已经弹过」不分来源：先按过快捷键弹出系统窗，再点按钮也算。
27.3 上每次启动也调一次 `AXIsProcessTrustedWithOptions`：App 请求过，「+」的菜单里才会列出它。

请求之后每秒看一次授权（最多 10 分钟），到手就发 `Permissions.accessibilityGranted`：划词自动弹出和关键字展开的事件监听
只在启动时装，靠它补装，不用重启；首次引导窗和「设置 → 通用」靠它刷新。

### 步骤小窗 `AccessibilityGuideWindow`

浮动、不抢前台的小面板，和系统设置并排看着做；进所有桌面和全屏空间（打开系统设置常会切桌面）。写明完整路径（跳转只到「隐私与安全」首页时也能照着找）、三步、「打开系统设置」「重启 Baobox」。
每秒看一次授权，拿到了就换成「已授权」。

## 3. 还没在真机验证的（27.3）

写的时候手上的 Mac 是 27.2.1。升级后要看：跳转落在哪一页；按钮的中文名（苹果帮助页写「绕过系统保护」，开发者说界面上英文是 Override System Protections）；
授权后 `AXIsProcessTrusted()` 是否要重启才变；系统自己还弹不弹窗。
