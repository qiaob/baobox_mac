# CLAUDE.md — Baobox 项目速览

给未来的 Claude / Codex 会话：**读这一页即可掌握项目，无需全量扫描**。深入某模块时再读对应源码与 `docs/`。

## 这是什么

**Baobox** —— macOS 菜单栏常驻的「效率工具集合」App（对标 CleanShot X + Paste，再加一组开发者工具）。一个 App 内置多个工具，统一入口 / 快捷键 / 设置。无 Dock 图标（`LSUIElement`），**非沙盒 + Hardened Runtime**，bundle id `com.baobox.app`。

- 技术栈：**Swift 5.9 · SwiftUI + AppKit 混合 · macOS 14+ · 零第三方依赖**（例外三个：网络抓包把 mitmproxy（MIT）官方的 macOS 包整个打进 App 包当内核 —— `make vendor` 按固定版本 + SHA-256 下载、不进 git，带着原作者的签名、不重签，只带 Apple 芯片版，见 `docs/packet-capture/TECH_DESIGN.md` §2；离线翻译把 llama.cpp 官方预编译的 `llama-server` 作为子进程打进 App 包 —— `make vendor` 按固定构建号 + SHA-256 下载、不进 git，模型文件由用户在 App 里单独下载，见 `docs/translation-engine/DESIGN.md`；朗读译文的「Baobox 同传」虚拟麦克风是 BlackHole（GPL-3.0）源码改名编译的音频驱动 —— `make vendor` 按固定版本 + SHA-256 下载源码编译、打进 App 包，用户在设置里点安装才装进系统，见 `docs/live-translate-voice/DESIGN.md`）。
- 工程用 **XcodeGen** 生成（见 `mac/project.yml`，`sources: - Sources`（相对 mac/） 全量 glob，新增 `.swift` 文件自动纳入，无需改 project.yml）。

## 构建与验证（重要）

- **本仓库在 Linux 开发环境，无法本地编译 macOS 部分**；macOS 构建工作流 `.github/workflows/build-macos.yml` 手动触发或推到 `main` / `claude/**` 时自动跑，产物可直接下载。改代码务必**保守**：只用项目里已出现的 API 与 Apple 稳定公开 API，不引入新框架、不用 Swift Charts / Observation 宏。
- Mac 上构建：`brew install xcodegen && xcodegen generate && open Baobox.xcodeproj`（或 `xcodebuild -scheme Baobox build`）。
- Mac 有单元测试 target `BaoboxTests`：纯逻辑测试，只编 `mac/Tests/` 与 `mac/project.yml` 里 `BaoboxTests.sources` 列出的纯逻辑源码（用量 `Core/CLIUsage/`、会话索引 `Core/CLISession/`、会议引擎接口 `Core/MeetingEngine/`、会议纯逻辑 `Modules/Meeting/Logic/`、通知模型与判断 `Core/Notify/Model/`、网络检测的判定与测速 / 网速纯逻辑 `Modules/NetCheck/Logic/` 等），不链接、不启动 App；要测的代码只能依赖 Foundation 和这些目录。在 `mac/` 下 `xcodegen generate && xcodebuild -scheme Baobox test` 就能跑（或在 Xcode 里 ⌘U）；macOS 构建工作流每次也跑。
- Windows / Linux（Rust）不在这个仓库：2026-11-22 拆到 [qiaob/baobox_windows](https://github.com/qiaob/baobox_windows)、[qiaob/baobox_linux](https://github.com/qiaob/baobox_linux)，两边共用的 Rust 库在 [qiaob/baobox_shared](https://github.com/qiaob/baobox_shared)（按标签作 Cargo git 依赖）。工具链、fmt / clippy 规则见各仓库的 CLAUDE.md。
- 无法编译时的自查：① 只引用真实存在的类型/方法（先 grep 确认签名）；② 每个 `L()` / `Text()` 的 key 都已入 `Localizable.xcstrings`（可跑下方脚本校验）；③ 所有 `@Published` 只在主线程写；④ `Process` / `NWConnection` / `URLSession` 不在主线程同步等待。

## 仓库结构

```
mac/       macOS 实现（Swift + SwiftUI/AppKit）—— 下文说的一切都在这里
docs/      产品文档与使用手册
assets/    桌面宠物的可下载形象包（Mac 版 `PetCatalog` 按固定提交下载；Windows 仓库另有一份）
```

**改 macOS 代码请进 `mac/`**。2026-11-22 起其他平台各在自己的仓库：
[baobox_windows](https://github.com/qiaob/baobox_windows)、[baobox_linux](https://github.com/qiaob/baobox_linux)，
两者共用的 Rust 纯逻辑（几何、选区状态机、标注模型、长截屏拼接、文件名规则、剪贴板历史……）在
[baobox_shared](https://github.com/qiaob/baobox_shared)，架构说明见那边的 `docs/ARCHITECTURE.md`。
Mac 不链接这些 Rust 代码，共享的是规格与算法。

## 架构（框架先行，加工具 = 加模块）

```
BaoboxMain(@main，纯 AppKit 入口；不用 SwiftUI App —— 否则主菜单归 SwiftUI 管，「编辑」菜单会被换掉、⌘V 失灵)
└─ AppDelegate                      # Sources/App/AppDelegate.swift —— 注册所有模块 + 主菜单
   ├─ ToolRegistry                  # 模块注册表；registry.register(...) 的顺序 = 菜单顺序
   ├─ StatusItemController          # Sources/App/ —— 菜单栏 NSStatusItem，menuNeedsUpdate 重建菜单
   └─ OnboardingController          # 首启权限引导（屏幕录制 / 辅助功能）
```

核心协议 **`ToolModule`**（`mac/Sources/Core/ToolModule.swift`）：每个工具实现 `id / name / symbolName / submenuItems() / hotkeys() / settingsTab() / activate() / willTerminate()`（可选 `settingsAction`：二级菜单「<工具>设置…」改为模块自己的动作，默认 nil = 开设置窗口那一页；可选 `aiFeatures()`：用到模型的功能，进「AI」页的功能表；可选 `presentationRoles()`：替框架承担的呈现角色，目前只有桌面宠物交出通知呈现端、浮窗挂靠点（`AccessoryHost`：会议控制条经 `AccessoryDock` 挂到宠物头顶）与休息画面主角（`BreakCompanion`：专注与健康借它走到屏幕中央陪你休息，只发意图、姿态归宠物），`ToolRegistry.activateAll()` 在任何模块 `activate()` 之前装进 `Core/Presentation/` 的 `PresentationHub`、之后只读，见 `docs/notify-core/DESIGN.md` §3.3），向 `ToolRegistry` 注册即接入菜单栏、二级菜单、设置 Tab、全局快捷键。**框架不认识具体工具**。

共享基础设施（`mac/Sources/Core/`）：`HotkeyCenter`（Carbon 全局快捷键，单例转发 C 回调）、`KeyCombo`、`Permissions/`（屏幕录制 / 辅助功能；**权限名与系统设置路径随系统版本变，文案里不写死，用 `Permissions.accessibilityName / screenRecordingName / privacyPath`**，请求辅助功能一律走 `requestAccessibility(_:)`，见 `docs/permissions/DESIGN.md`）、`Geometry`（CG↔AK 坐标系转换，最易错点）、`ClosureMenuItem`（带 hotkeyID 的菜单项；`multiLineTitle` 拼「标题 + 小号次要色副标题」的多行标题）、`TappableDisclosure`、`L10n`（本地化）、`Terminal/`（`TerminalLauncher` 在偏好终端里跑命令（脚本写到 `Baobox/Terminal/launch/`）、按 tty 选标签页，`TerminalAppPreference`、`TerminalFocus`；Claude 专有的续接与按进程找在模块的 `ClaudeTerminal`，见 `docs/codex-assistant/DEDUPE-P2.md` §2.4 类 5）、`Shell`（单引号转义 `quote`、跑小命令取 stdout `output`，进 `BaoboxTests`）、`CLIFormat`（Claude Code / Codex 助手共用的展示格式化：费用、token、倒计时、字节、相对时间、星期名；`ClaudeFormat` / `AIToolsFormat` 是它的 typealias，「N 天 M 小时」的文案 key 由模块给）、`CLIVersion`（两个助手共用的版本检查：本机 `--version`、npm 最新版）—— 这两个进 `BaoboxTests`，见 `docs/codex-assistant/DEDUPE-P2.md` §2.4 类 2、类 9、`PasteboardBorrow`（借剪贴板取一次文字再还原，剪贴板历史据此跳过；`paste(_:)` 借剪贴板 ⌘V 插入文字）、`TextInserter`（把文字插入前台 App 的焦点：AX → 粘贴 → 复制，听写用）、`AudioCaptureCoordinator`（录音类功能互斥登记：会议 / 实时翻译 / 听写同一时刻只有一个在用语音识别）、`MCP/`（**本地 MCP 服务**：`MCPHTTPServer` 监听 + `MCPToolHandler` 协议（异步回复、图片结果、可选令牌），网络抓包和 AI 操作电脑共用；写进各客户端配置的是 `Modules/ClaudeCode/MCPClientRegistration`）、`EventFile/`（Claude Code / Codex 助手共用的事件文件：hook / notify 脚本一行一个 JSON 追加进来，`EventFileFollower` 启动时在后台建文件、超限截断，回主线程回放已有行，之后跟随新行；纯 Foundation，进 `BaoboxTests`，见 `docs/codex-assistant/DEDUPE.md` §4.2）、`Notify/`（**通知内核**：所有模块投递通知（`NotifyCenter.shared.post`）、挂勿扰（`NotifyDND`）的入口；宠物开着由宠物气泡呈现，关着回退系统通知；设置在 `NotifySettings`；来源开关、去重、勿扰时攒不攒、摘要、历史这些判断在 `Model/NotifyLedger`（纯 Foundation，和通知模型 `Notice` 一起进 `BaoboxTests`），见 `docs/notify-core/DESIGN.md`）、`Translation/`（两个翻译模块共用：语言表 + 语种检测、引擎解析、离线模型下载与 `llama-server` 进程管理、设置区块；`SpeechSettings` = 说话语言与专有名词表，字幕与同传、会议、听写共用，键名仍是 `livetranslate.*`）、`MeetingEngine/`（**会议引擎接口**：`MeetingEngine` 协议 + 值类型（句子、说话人、电平、配置、事件）与自由听译写会议库的 `FreeListeningLibrary`，只依赖 Foundation；会议只认这个协议，实现是字幕与同传那边的适配器 `LiveTranslateMeetingEngine`，装配只在 `AppDelegate.meetingEngine` 一处，见 `docs/meeting/ENGINE.md`）、`CLISession/`（Claude Code 助手与 Codex 助手共用的**会话索引**：`CLISessionIndex<Format>` 基类管刷新 / 复用 / 排序 / 删除 / 导出 / 磁盘缓存 / 清理旧会话，两个模块各写一个 `CLISessionFormat`（会话文件在哪、怎么快扫、怎么导出、缓存放哪），`ClaudeSessionIndex` / `CodexSessionIndex` 是它的非泛型子类；会话数据源协议 `CLISessionSource`（面板与中心窗口会话页共用，两个模块各一个 `ClaudeSessionSource` / `CodexSessionSource`）也在这里；只依赖 Foundation + Combine，`BaoboxTests` 有单元测试，见 `docs/codex-assistant/DEDUPE.md` §4.1）、`QuickSwitch/`（Claude Code 助手与 Codex 助手共用的**快速切换面板部件**：窗口外壳 `QuickSwitchPanelHost`、键码 `QuickSwitchKey`、过滤与选中 `QuickSwitchSelection`、会话栏视图（外框 / 搜索栏 / 会话列表 / 行 / 底栏）；两边不同的四件事（会话从哪来、第二行写什么、怎么续接、复制什么命令）在各自的会话数据源（`CLISession/` 的 `CLISessionSource`），Claude 的「最近文件」模式留在 Claude；`QuickSwitchLogic.swift` 只依赖 Foundation，进 `BaoboxTests`，见 `docs/codex-assistant/DEDUPE.md` §4.3）、`CLICenter/`（两个助手的中心窗口共用的视图：会话页 `CLISessionsPage`（搜索、斑马纹列表、悬停四个按钮、右键、导出、删除；第二行、续接、复制的命令走数据源，文案由模块传）；用量页的部件 `CLIUsageViews`（卡片 `cliCenterCard()`、刷新、指标、预算条、周标注、明细表 `CLIUsageBucketTable`、调用统计的两种分组），卡片怎么拼、列、文案留模块；见 `docs/codex-assistant/DEDUPE-P2.md` §2.4 类 1）、`AI/`（**AI 服务层**：用到模型的地方都从 `AIService` 进；「AI」页接入多个服务商、每个服务商挂多个起了名字的模型（`AIModelStore`），每个功能单独选模型（模块用 `aiFeatures()` 声明，同 `hotkeys()` 之于快捷键页）；本地转调 `OfflineTranslator`，云端 = Claude / OpenAI 兼容，Key 在钥匙串，出错自动退回本地，见 `docs/ai-service/DESIGN.md`）。设置窗口在 `mac/Sources/Settings/`（含「AI」页）。

## 模块清单（`mac/Sources/Modules/<名>/`，菜单顺序 = 注册顺序）

| 模块 | id | 说明 |
|---|---|---|
| Screenshot | `screenshot` | 智能截图（窗口/区域/全屏）、标注、贴图、**长截屏（滚动拼接）**、**屏幕取字 OCR**、录屏、历史。ScreenCaptureKit；截图与取字每次先冻结整屏（按快捷键那一刻定格，菜单开着也截得到），见 `docs/scrolling-capture/`、`docs/screenshot-ocr/`、`docs/screen-draw/` |
| ScreenDraw | `screendraw` | **屏幕标注画笔**：直接在屏幕上圈画（绘制 / 穿透两态），讲解演示用。模块壳 `ScreenDrawTool` 在 `Modules/Screenshot/`（共用标注引擎），快捷键 id 沿用 `screenshot.draw`。`docs/screen-draw/DESIGN.md` |
| Clipboard | `clipboard` | 剪贴板历史、搜索、回填粘贴、收藏、隐私过滤（敏感内容开关）、落盘加密（AES-GCM + Keychain，见 `ClipboardCrypto`）、**预览区文本工具**（JWT/JSON/XML/时间/URL/Base64 识别 + 转换动作 + 二维码；识别器在 `Core/TextTools/`（快速入口也用），预览区专有的通用动作在模块的 `TextTools/CommonTextActions.swift`，`docs/clipboard-text-tools/`）、**文本片段**（= 手工创建的收藏条目 + 关键字展开，见 `SnippetExpander`，`docs/snippets/`） |
| Caffeinate | `caffeinate` | 防休眠（IOPMAssertion），定时 |
| FocusHealth | `focushealth` | **专注与健康**：专注计时（番茄钟，专注中勿扰）+ 健康提醒（喝水 / 站立 / 护眼 / 整段休息，可增删改）。提醒经桌面宠物呈现；强提醒 = 宠物走到屏幕中央变大陪你休息（轻松 / 标准 / 严格三档，标准起变暗并拦截键鼠），宠物关闭时回退全屏画面。避让开会（麦克风占用）/ 全屏 / 录屏，离开电脑算自然休息。**专注历史**（`history.jsonl` 只追加、留 400 天；设置页顶部「今天 · 本周 · 连续天数」、菜单一行「今天专注 N 分钟」，`docs/focus-health/HISTORY.md`）。`docs/focus-health/` |
| WindowManager | `windowmanager` | 窗口贴边/四分屏/居中/跨屏、布局快照（AX 权限，多显示器） |
| MenuBarManager | `menubar` | **菜单栏管理**：设置里给每个菜单栏图标选显示 / 隐藏（看不见的占位项 + 模拟 ⌘ 拖，用户不碰分隔线），隐藏的与此刻被挤掉 / 被刘海挡住的放在 Baobox 主菜单最上面一行（`ToolModule.statusMenuHeaderItems`），点一下 = 让它回到屏上再点；Baobox 图标一键挪到最右，Baobox 自己的临时图标排在它右边（`StatusItemController.makeCompanionItem`）。默认关。`docs/menubar-manager/` |
| ClaudeCode | `claudecode` | Claude Code CLI 助手：会话续接、**最近文件**（面板文件模式，会话写过的文件按类别用偏好 App 打开）、用量/额度（5h + **周窗口**）、报表、审计、hooks、配置可视化、statusline、MCP 面板。纯本地文件，`docs/claude-code-assistant/` |
| AITools | `aitools` | **Codex 助手**（Cursor 已移除）：会话续接、用量/报表（5h+周）、中心窗口、配置可视化、完成通知、维护。`docs/codex-assistant/DESIGN.md` |
| NetCheck | `netcheck` | **网络检测**（2026-11，原名网络泄露检测；窗口顶部分段切换「IP 检测」|「测速」|「诊断」|「路由」|「端口」）。**IP 检测**：测 IPv4 / IPv6（ipapi.is）、DNS（bash.ws）、WebRTC（隐藏 1×1 `WKWebView` 跑 `RTCPeerConnection` 收集 ICE 候选，做法同手机互传；和 IPv4 / IPv6 都不同的地址另查归属，最多 3 个）、时区五项，列成一张表（IP · 国家 · 归属）；国家、归属、地址、时区四样各自比，对不上就是「不一致」、按多数把对不上的格子标红（没有「正确值」，不判泄露；国家按 ISO 两位代码比，公共 DNS 的国家不参加，`docs/netcheck/COMPARE.md`）。只在用户点「立即检测」时测，结果不落盘；ipapi.is 的 key 在钥匙串。回包解析与地址分类和 baobox_shared 的 `netcheck` 同一套，呈现不再跟它走（纯逻辑 `Logic/` 进 `BaoboxTests`，文案在 `NetCheckText`）。**测速**：对着 speed.cloudflare.com 测延迟（扣掉 `Server-Timing`）、下载、上传（各 4 条流、一条流一个 URLSession，6 秒去掉起速 1.5 秒，上限 500 MB / 300 MB），走系统网络设置，只在用户点了才测、结果不落盘；**菜单栏实时网速**（默认关）：紧挨主图标的状态项，每 2 秒读网卡计数（名单 `NET_RT_IFLIST2`，64 位字节数走 IFMIB —— `NET_RT_IFLIST2` 给普通进程的只有低 32 位；只算 `en*` / `pdp_ip*`，VPN 隧道不重复算），文字画进定宽模板图（`↓1.2M/s`），见 `docs/netcheck/SPEED.md`。**路由追踪**：系统自带的 `/usr/sbin/traceroute`（IPv6 用 `traceroute6`，setuid，不要管理员权限）逐行解析成跳，默认 ICMP、可切 UDP，每跳 3 次、最多 30 跳、末尾连续 6 跳不回就停；主机名本机反查，归属默认查 ipapi.is（页面开关，只查公网地址），见 `docs/netcheck/TRACEROUTE.md`。`docs/netcheck/DESIGN.md` |
| KeyboardNav | `keyboardnav` | 键盘点击：给可点元素打字母标签、连续点击、键盘滚动（AX 权限）。`docs/manual/keyboard-nav.md` |
| AIGuide | `aiguide` | **AI 操作电脑**（2026-12）：本地 MCP 服务 `baobox-computer-use`（127.0.0.1:9292，默认关），任意 AI 可接；三个工具 `look`（读窗口元素 / 菜单路径，可带截图）、`point`（屏幕上画圈 + 气泡，等用户自己点）、`clear`。每个客户端一个令牌（钥匙串），每个「客户端 + App」要用户同意（允许一小时 / 一直 / 不允许）。另有单独开关（默认关）「允许 AI 替你操作」，再加 `open_app` / `click`（可长按）/ `type` / `press` / `drag` / `scroll` 和 `run_steps`（一次交一串步骤）：操作授权单独问（同样三档），撤不回来的每次问，Esc 停；合成鼠标键盘事件只在 `GuideInput`，规则只在 `Logic/GuideActionPolicy`。`docs/ai-guide/DESIGN.md`、`ACTIONS.md`、`STEPS.md` |
| Meeting | `meeting` | **会议**（#42）：线上会议（麦克风 + 系统声音混成一路进一个识别器，按两路音量标「我 / 对方」）/ 线下会议（仅麦克风）/ 自由听译（= 实时翻译）；控制条（暂停、🔖 标记、速记、字幕、结束）、菜单栏录音指示 / 下一场倒计时、`meeting` 勿扰、本地纪要模板（默认 / 站会 / 1:1 / 面试）与行动项、会议库（`Application Support/Baobox/Meetings/`，旧实时翻译记录按引用迁入）。日历（EventKit，设置里打开才申请权限）、会前提醒、一键入会、会议检测（会议 App + 麦克风占用 / 日历会议已开始）、会议库窗口（搜索、行动项、会前简报、系列时间线、周报）、设备自检。引擎经 Core 的 `MeetingEngine` 协议驱动（实现 = 实时翻译 `LiveTranslateController` 包一层的 `LiveTranslateMeetingEngine`，#107）。`docs/meeting/` |
| LiveTranslate | `livetranslate` | **实时翻译 / 字幕与同传**（独立入口已删，#106：不再注册成工具，菜单项「开始自由听译」、设置、`livetranslate.toggle` 快捷键都在「会议」里；这里是会议的引擎层）：麦克风 / 系统声音（SCK 只采音频）→ 识别（macOS 26 用 SpeechAnalyzer，否则 SFSpeechRecognizer 分段，自动回退）→ 翻译（macOS 15+ 系统翻译，否则 / 不支持的语言用离线模型 Hy-MT2）→ 屏幕底部字幕条。说话语言可选「自动（A / B）」：双识别器逐句判别语种；AI 纠正中文识别错字（本地 Qwen3-1.7B）；可朗读译文并送进会议（虚拟声卡 BlackHole）/ 外放。`docs/live-translate/DESIGN.md`、`docs/live-translate-voice/DESIGN.md` |
| SelectionTranslate | `selectiontranslate` | **划词助手**（#85，原划词翻译）：选中后先弹动作条（翻译 · 学习 · 润色 · 改写 · 地道英文 · 解释 · 总结 · 自定义动作），AI 动作走 `AIService`，改写类在可写输入框里可替换原文（替换前 AX 核对选区），⌥ + 数字 / 键盘模式 / 各动作直达快捷键（临时快捷键 `HotkeyCenter.registerTransient`）；「学习」= 离线 ECDICT 词典卡 + 整句点词 / 朗读高亮 / 跟读，见 `docs/selection-translate/ASSISTANT.md`。底层：全系统选中文字就地浮层翻译 + 朗读（AX 取词 / 借剪贴板兜底（App 自己的「拷贝」菜单项，终端等 AX 读不到的 App 自动弹出也能用）/ 框选 OCR；原文语种自动识别，译成可选语言；系统翻译 / 离线模型，macOS 14 也能翻）。`docs/selection-translate/` |
| Dictation | `dictation` | **语音听写**（#45）：按住说话 / 连续听写（开始·结束听写，出厂快捷键 ⌥Space：一句定稿就上屏，可以一直说，安静 30 秒自动结束）/ 长听写（收集面板，可编辑再插入）；录音条不抢焦点，Esc 取消；识别走自己的 `SFSpeechRecognizer`（taskHint 听写、优先设备端、术语表共用），默认中英自动判别（低置信度时换语言重认；连续听写与长听写按停顿切段、逐句判）；后处理：语音指令、口头禅过滤、标点规整、可选本地 AI 润色（按 App）；插入按可靠性降级：AX 写入焦点（读回校验）→ 借剪贴板 ⌘V（不进剪贴板历史）→ 复制 + 提示（密码框 / 无权限）。听写历史只存文本。`docs/dictation/` |
| PhoneTransfer | `phonetransfer` | **手机互传**：扫码连接，Mac ↔ 手机互传文件和文字，手机只用浏览器。局域网模式 = `NWListener` 极简 HTTP 服务（令牌 + Mac 端允许）；公网模式 = 隐藏 `WKWebView` 跑 WebRTC DataChannel（UDP 打洞，**不做中继**），信令 AES-GCM 加密后经公共 ntfy.sh / MQTT 中转。网页在 `Resources/PhoneTransfer/`（folder 资源，同一份由 `pages.yml` 发布到 GitHub Pages `/transfer/`）。`docs/phone-transfer/` |
| NetCapture | `netcapture` | **网络抓包**（v2，2026-11）：内核是包内的 mitmproxy（`mitmdump` 子进程，开始抓才起、停止就退），经桥脚本 `Resources/NetCapture/baobox_bridge.py` 用标准输入输出通信（`NetCaptureEngine`）；HTTP/1.1、HTTP/2、WebSocket 明文，握手失败的域名自动放行；引擎另开一个只听本机的 SOCKS5 端口（苹果的 WebSocket 只走 SOCKS，经 SOCKS 进来的只解密 443）。菜单只有「打开抓包窗口」，所有操作在窗口里：三个标签页「配置 / HTTP / WebSocket 包 / TCP 包」+ 暂停 / 停止全部；「配置」页四个总开关（本机〔HTTP / WebSocket / TCP 子开关〕、手动代理、WireGuard〔多台设备，一台一份密钥 + 一个 UDP 端口 + 一张二维码，添加时起名；设备表 `WireGuardDeviceStore` + `Logic/WireGuardDevices`，事件带 `wg` 认设备，见 `WIREGUARD-DEVICES.md`〕、给其他设备装证书〔`ConfigPageServer`〕）任意一个开着引擎就在跑，监听组合跟着开关变（`NetCaptureSession`），总开关不跨启动保存；「TCP 包」记原始 TCP（`TCPStore`，协议识别 `Logic/TCPProtocol`）；XMPP 的 STARTTLS 在 `<proceed/>` 之后由引擎接管 TLS、解密后的内容记在同一行（桥里的 `StartTLSLayer`，事件 `tcp_tls`，见 `STARTTLS.md`）；三栏列表、局域网设备逐台允许、本地 MCP（能改全部配置、看两种包，开关记住）。抓包的设置全在窗口的「配置」页（证书、解密范围、本地 MCP、高级 → 端口与上限），设置窗口那页只剩入口，菜单「网络抓包设置…」经 `ToolModule.settingsAction` 打开配置页（`CONFIG-LAYOUT.md`）。Intel 或包里没有引擎时置灰。菜单顺序在 Codex 助手之后。`docs/packet-capture/`（窗口与开关见 `CONTROL.md`） |

## 约定（写代码前必读）

1. **并发**：UI/状态类标 `@MainActor`；重 IO 走后台再回主线程，统一用
   `DispatchQueue.global(qos:.utility).async { … DispatchQueue.main.async { MainActor.assumeIsolated { …@Published 写… } } }`。
2. **菜单构建零磁盘 IO**：`submenuItems()` / `menuNeedsUpdate` 里只读内存缓存，后台刷新由 `activate()` 启动的服务负责。
3. **本地化**：所有用户可见文案走 `L("ns.key")`（AppKit / 纯 Swift）或 SwiftUI `Text("ns.key")` key 字面量；**每个 key 必须在 `mac/Sources/Resources/Localizable.xcstrings` 里有 en + zh-Hans 两种译文**，沿用文件里**紧凑单行 JSON** 格式，保持 JSON 合法。带参 key 形如 `ns.key %@` / `%lld`，Swift 侧用插值 `L("ns.key \(x)")`。命名空间按模块：`screenshot.* clipboard.* … claudecode.* aitools.* netcapture.*`。
4. **安全改用户文件**：读-改-写 settings.json / .claude.json / config.toml 等**只动自己的键、保留未知字段/注释**，写前备份同名 `.baobox.bak`。JSON 用 `JSONSerialization`；TOML 用行级/块级编辑（见 `CodexEnv.swift` 的 `CodexTOML`），不写通用解析器。
5. **解析全程容错**：外部文件字段缺失/类型不符只跳过或降级，**决不 crash**（无 force-unwrap、无 `try!`）。
6. **快捷键**：易冲突的组合出厂**不绑定**（`defaultCombo: nil`），由用户在快捷键页自设；纯菜单操作的模块 `hotkeys()` 返回 `[]`。
7. **未安装即降级**：依赖外部 CLI 的模块（ClaudeCode/AITools/NetCapture）在目录/二进制不存在时显示一条置灰引导，不报错、不启动后台服务。
8. **支持目录**：`~/Library/Application Support/Baobox/<模块>/`；各模块独立子目录避免串扰。写盘失败别用 `try?` 吞掉：
   调 `StorageWriteFailure.report(数据名, reason:)`（`Core/StorageWriteFailure.swift`，记 fault 日志 + 同一份数据只提示一次，#101）。

## docs/ 布局

- 多平台架构（目录划分、什么共用、移植差异、各平台进度）已随拆仓库移到 [baobox_shared/docs/ARCHITECTURE.md](https://github.com/qiaob/baobox_shared/blob/main/docs/ARCHITECTURE.md)；`docs/multiplatform/README.md` 只留一条指路。
- `docs/manual/` —— **使用手册**：每个工具、每项功能的完整说明（面向用户，README 里的链接都指向这里）。
- `docs/REQUIREMENTS.md` / `docs/TECH_DESIGN.md` —— 全局需求与 M1 技术设计（第 6 节是模块规划总表）。
- `docs/design/ui-design-v1.html` —— UI 设计稿与**设计令牌（配色）**：accent 浅 `#17A398` / 深 `#2BC4B8`，深浅两套变量。
- `docs/claude-code-assistant/` —— REQUIREMENTS + TECH_DESIGN + `WEEKLY_QUOTA.md`（周额度增量）+ `RECENT_FILES.md`（最近文件增量）。
- `docs/codex-assistant/DESIGN.md` —— Codex 对齐 Claude Code（取代 `docs/cursor-codex-assistant/` 的 Codex 部分）。
- `docs/screen-draw/DESIGN.md` —— 屏幕标注画笔（同一套标注引擎换一块画布；绘制/穿透两态）。2026-11 起是菜单栏一级入口（`ScreenDrawTool`），代码仍在 Screenshot 目录、与截图共用标注引擎。
- `docs/desktop-pet/` —— 桌面宠物：DESIGN（总设计）、INTERACTION、PACKS（素材包）、ROAM（活动范围 / 跳窗口）、VRM（二次元人形 + 程序化动作）、ENTRANCE（黑洞出场 / 退场）、SETTLE（找个不碍事的地方待着 + 原地动作）、WAKE（系统睡眠唤醒、动画重建与看门狗，日志 category `pet`）、MOCAP（心情好 / 活泼时的走路用开源真人动捕数据）、MOTIONS（人形动作用 3d-resources 动作库的：打包脚本 `mac/scripts/motions/`、道具、舞刀弄枪、装不下时的大画布）、LIBRARY（设置里填 3d-resources 仓库的路径 / 链接直接装形象；会飞、蹦得高的按动作取景）。
- `docs/notify-core/DESIGN.md` —— 通知内核搬出桌面宠物（#108）：`Core/Notify/`（`NotifyCenter` / `NotifyDND` / `NotifySettings`，键名不变）；宠物替别的模块做的事（通知呈现 / 会议控制条挂靠 / 休息画面主角）改成 Core 的呈现角色，由框架在启动时接上；§4 是分 PR 的迁移步骤。
- `docs/permissions/DESIGN.md` —— 权限的名字与授权引导：辅助功能在 macOS 27 / 27.3 改名改步骤，按系统版本取名、27.3 起的步骤小窗。
- `docs/focus-health/` —— 专注与健康 REQUIREMENTS + TECH_DESIGN：计时规则（用电脑的时间 / 实际时间 / 固定时刻、自然休息）、专注—休息状态机、避让与撞车、休息画面（借宠物渲染视图放大、拦截边界、看门狗）；HISTORY（专注历史：记什么、写入点、400 天、统计口径）。
- `docs/data-export/DESIGN.md` —— 数据导出 / 导入（设置 → 通用 → 数据）：一个明文 JSON（片段、听写历史、专注与健康的提醒 / 设置 / 历史），导入只合并不覆盖；代码在 `mac/Sources/Settings/DataExport/`。
- `docs/snippets/DESIGN.md` —— 文本片段（片段 = 手工创建的收藏条目，不另开数据源）+ 关键字展开的隐私边界与事件时序。
- `docs/meeting/` —— 会议 REQUIREMENTS + TECH_DESIGN（§9 第一段落地记录：引擎配置、混音与说话人、结束冲刷、会议库；§10 第二段：日历、提醒、检测状态机、会议库窗口、周报、自检、菜单迁移）。
- `docs/meeting/ENGINE.md` —— 会议引擎接口（#107）：会议与字幕与同传之间的 `MeetingEngine` 协议、线程与事件约定、适配器、装配点，meeting.md 与纪要归会议，分 8 个 PR 的迁移步骤与回归清单。
- `docs/dictation/` —— 语音听写 REQUIREMENTS + TECH_DESIGN：三种唤起、快捷键松开事件、识别与换段、文本后处理顺序、插入降级与「只粘贴」名单、Esc 拦截。
- `docs/live-translate/DESIGN.md` —— 实时翻译：分段识别（停顿 / 45s 切段）、翻译节流（finals 全翻 + 最新 partial）、字幕条窗口。
- `docs/ai-service/DESIGN.md` —— AI 服务层（#86）：服务商与模型（两层）、功能表（模块声明、每个功能选一个模型）、Claude 与 OpenAI 兼容客户端、钥匙串、退回与冷却、实时字幕走云端的节奏、纠错 + 翻译合一、设置页「AI」；§8 记着下一版的「一键部署本地大模型」。
- `docs/translation-engine/DESIGN.md` —— 翻译引擎共享层：系统翻译 / 离线模型（Hy-MT2-1.8B + 内置 llama-server）、文字语种检测、语音双识别器（自动识别说的是哪种语言）。
- `docs/phone-transfer/` —— 手机互传 REQUIREMENTS + TECH_DESIGN：局域网 HTTP 接口、加密信令格式、三个公共信令后端、WebRTC 建连与 NAT 诊断、DataChannel 分块协议、WKWebView 宿主桥。
- `docs/packet-capture/` —— 网络抓包 v2（2026-11）：REQUIREMENTS（五个一键场景、三栏窗口）+ TECH_DESIGN（内核换成包内的 mitmproxy、桥脚本的事件与指令、§1 探针与实测记录（含还没验证的几项）、§10 分步落地）；`TOOLS.md` = 第二批功能的方案（筛噪音、请求参数分栏、重发、Mock、Protobuf / gRPC 解码；引擎侧已实现，Swift 侧待做）；`WIREGUARD-DEVICES.md` = WireGuard 多台设备（一台一张码、迁移、设备栏按名字显示）；`STARTTLS.md` = XMPP STARTTLS 解密（用 Baobox 自己的证书接管，不要私钥）；`TLS-FINGERPRINT.md` = 握手失败自动放行按「设备 + 域名 + 客户端 TLS 指纹」记（浏览器和 App 互不影响）；`TECH_DESIGN_V1.md` 是自研内核的旧方案，留档。
- `docs/netcheck/SPEED.md` —— 网络检测的测速（Cloudflare 接口实测、延迟扣服务端时间、四条流各一个会话、窗口计算）与菜单栏实时网速（网卡筛选、计数容错、定宽模板图），§9 落地记录。
- `docs/netcheck/DESIGN.md` —— 网络检测的 IP 检测：五项（IPv4 / IPv6 / DNS / WebRTC / 时区）各看什么、请求顺序、WebRTC 探测（隐藏 WKWebView）、隐私边界；解析与 baobox_shared 的 `netcheck` 同一套，呈现不再跟它走。
- `docs/ai-guide/DESIGN.md` —— AI 操作电脑：三个 MCP 工具、画圈与跟踪、令牌与授权、为什么先只指不点、探针实测；§9 落地记录（菜单层级、密码框与截图、交出内容前复查）；`ACTIONS.md` = 替用户操作（各个工具、规则、刹车、有意没管的）；`STEPS.md` = 一次交一串步骤（怎么找元素、什么时候停）；`SCRIPT.md` = 本机跑 AI 写的脚本（方案，放下了没做）。
- `docs/netcheck/TRACEROUTE.md` —— 网络检测的路由追踪：用系统 traceroute、参数、输出解析（续行、`!H` 标记）、连续不回就停（门槛 6 的依据）、主机名与归属、TUN 提示。
- `docs/netcheck/COMPARE.md` —— IP 检测页的呈现：一张表、四样各自比、一致 / 不一致、按多数标红（没有「正确值」）；§10 落地记录。
- `docs/scrolling-capture/DESIGN.md` —— 长截屏（滚动拼接）与「别的 App 菜单被截没了」的修复（issue #6）。
- `docs/screenshot-ocr/DESIGN.md` —— 屏幕取字（Vision 本地 OCR + 二维码识别），嵌在截图模块内、不单独立 `ToolModule`；识别器下沉为 `mac/Sources/Core/TextRecognizer.swift`。
- `docs/clipboard-text-tools/` —— 剪贴板文本工具（格式识别 + 转换动作 + 二维码）REQUIREMENTS + TECH_DESIGN。独立的 QRCode 模块已随此特性移除，生成器下沉为 `mac/Sources/Core/QRCodeGenerator.swift`（NetCapture 也在用）；识别器（`TextFormatRecognizer` 们与注册表、开关）2026-11 下沉到 `mac/Sources/Core/TextTools/`，快速入口的文本识别也用它。

> 已移除的模块：**QRCode**（并入剪贴板文本工具）、**ColorPicker 取色器**（issue #7，整体删除）。`docs/TECH_DESIGN.md` §7-A.1 仅作历史留档。

**流程惯例**：新功能先在 `docs/<feature>/` 写需求 + 技术设计，再实现；文档为准，实现照文档。

## Git

- 开发在指定 feature 分支；提交信息末尾带 `Co-Authored-By: Claude …` 与 `Claude-Session:` 尾行。
- 提交者邮箱须 `noreply@anthropic.com`（`git config user.email noreply@anthropic.com && user.name Claude`）。
- ⚠️ 本环境**无可用的 commit 签名密钥**（`ssh-keygen` 缺失、签名 key 为空文件），提交会显示 Unverified —— 这是环境限制，非代码问题，邮箱正确即可。

## 发布（Release）

三步全自动，**不需要任何 secrets**（流程 2026-08-02 起生效，v0.0.0-test 实测通过）：

1. `project.yml` 里 **只有 `MARKETING_VERSION` 一处**版本号改成新版本，`chore(release): X.Y.Z — 摘要` 直接提交 main。（`CFBundleShortVersionString` / `CFBundleVersion` 现在写的是 `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)`，跟着构建设置走 —— 以前写死字面量，导致工作流在命令行上覆盖版本号根本不起作用，v0.0.7 的包里仍写着上一版的号。）
2. `git tag vX.Y.Z && git push origin vX.Y.Z`。
3. `.github/workflows/release.yml` 自动：macOS Release 构建 + **ad-hoc 签名** → zip，`publish` 创建 GitHub Release 挂上产物（notes 自动生成，中文说明可事后 `gh release edit` 补，格式参照 v0.0.4；同名 Release 已存在时只补传产物，不报错）。Windows / Linux 在各自仓库发版（0.0.9 是最后一个三平台一起发的版本）。想先验证打包：Actions 里手动跑 Release（填个试打包版本号），产物在那次运行的 Artifacts 里，不发布。

背景与取舍：

- **无付费 Apple Developer 账号** → 没有 Developer ID 证书、不能公证。带证书导入 + notarytool 的旧工作流在 git 历史里（`ce39940` 之前），将来有付费账号可恢复；在那之前**不要**给工作流加 secrets 依赖。
- ad-hoc 产物仅用于**分发**：他人首次打开需右键 →「打开」；且 ad-hoc 的 cdhash 每次构建都变，覆盖安装会作废 TCC 授权（屏幕录制/辅助功能）。
- **用户自己的 Mac 一律装本地构建**（Apple Development 证书签名，TCC 授权跨版本稳定）：`cd mac && xcodegen generate` + `xcodebuild -scheme Baobox -configuration Release build`，产物 `ditto` 到 `/Applications`（先退出运行中的 Baobox）。若 `xcode-select` 指向 CommandLineTools，命令前加 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`。
- tag 触发的 workflow 取自 **tag 指向的提交**里的文件 —— 对旧 tag 重跑不会用新流程。
- 历史备注：v0.0.2–v0.0.4 实为本地构建手动 `gh release create` 发布（旧工作流因 secrets 缺失从未成功过）。

## 校验脚本

catalog JSON 合法性 + 静态 key 是否入表：

```bash
python3 -c "import json;json.load(open('mac/Sources/Resources/Localizable.xcstrings'));print('valid')"
```
