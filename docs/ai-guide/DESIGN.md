# AI 指引（第一版：只看、只指）

状态：方案已确认（2026-12-21，样式用 A），元素清单探针已过，实现中。代码名 `aiguide`。

## 1. 做什么

Baobox 在本机开一个 MCP 服务。任何支持 MCP 的 AI（Claude Code、Codex、Cursor……）接上后，能读到指定窗口里有哪些按钮，并在屏幕上圈出该点哪里、配一句说明。用户自己动手点。

典型一轮：用户在终端里问「备忘录怎么导出 PDF」→ AI 调 `look` 看备忘录 → 调 `point` 圈出「文件」菜单 → 用户点了 → `point` 返回「点了」→ AI 再看、再圈下一步。

**不做**：点击、输入、按键、滚动等任何代操作。代码里不出现合成鼠标 / 键盘事件，工具表里也没有这类工具。
也不做：内置对话、模型调用、录制步骤、stdio 转接。

## 2. 工具

只有三个。`point` 离不开 `look`：不先拿到元素位置，AI 只能猜坐标。说明和输出一律英文（同网络抓包的 MCP）。

### `look`

| 参数 | 说明 |
|---|---|
| `app` | App 名或 bundle id。不填 = 只列出当前有哪些窗口（App、标题、窗口号），不读内容 |
| `window` | 窗口号，不填 = 该 App 最前面的窗口 |
| `query` | 只要名字里含这段文字的元素 |
| `screenshot` | 默认 false。true 时附一张窗口截图 |

返回文字清单，编号带快照号（`s3e12`），旧编号不会误指到新元素：

    snapshot s3 · Notes · "All iCloud" · window 1820 · 1200x800
    s3e1  menu "File"
    s3e12 button "Share" at 940,18 40x28
    s3e13 text field "Search" value "周报" at 1010,18 160x28
    menus: File > New Note | File > Export as PDF… | …

- 没展开的菜单给出路径、不给位置：AI 知道该往哪走，先圈「File」，用户展开后再圈里面那项。
- 滚动到看不见的元素标 `offscreen`。
- 上限 300 个元素、扫描 1.5 秒；超了注明 `truncated`，提示用 `query`。
- 截图长边不超过 1568 像素，JPEG。坐标统一用「窗口左上角为原点的点」，截图尺寸和换算倍率写在文字里。

### `point`

| 参数 | 说明 |
|---|---|
| `element` | 元素编号 |
| `window`、`x`、`y`、`width`、`height` | 清单里没有的，按截图估一个区域（和 `element` 二选一） |
| `text` | 一句说明，最多 80 字 |
| `detail` | 可选的第二行，最多 120 字 |
| `step` | 可选的步骤号，显示在气泡左上角 |
| `wait` | 默认 true：等用户点了圈住的地方再返回；false 立即返回 |

返回值：`clicked` / `dismissed`（用户关了）/ `still_waiting` / `target_gone` / `offscreen`（没画，提示用户先滚动）/ `not_visible`（窗口不在当前桌面）/ `replaced`（被新的标记或 `clear` 顶掉）。`clicked` 晚半秒返回，等界面变完。

同一时刻只有一个标记，新的替换旧的。`wait` 一次最多等 45 秒，到点返回 `still_waiting`、标记留着，AI 用同样的参数再调就接着等，免得撞上客户端自己的工具超时。

### `clear`

去掉标记。

## 3. 屏幕上的样子

用 `mock/A-ring.png`：描边 + 气泡。另外两张是没选的：B 压暗其余部分、C 手绘红圈箭头。

- 圈跟着目标走：每 0.3 秒重读一次位置，窗口移动、滚动时跟上；目标没了就撤掉。
- 描边窗口整扇鼠标穿透，用户点的就是下面真正的按钮。气泡是另一扇小窗，只有 ✕ 能点，不抢焦点。
- 气泡放在目标旁边放得下的一侧，不盖住目标，不出屏幕。
- 气泡上写着是哪个 AI 在指。
- 关掉的办法：✕、Esc（只监听、不拦截，前台 App 照样收到）、菜单「清除标记」。没人等的标记 2 分钟后自动消失。
- 目标窗口在后面时不替用户切换，气泡第二行提示先切到该 App。

## 4. 权限与隐私

`look` 会把窗口里的文字交给 AI，多半会发到云端，所以：

1. **默认关**，在设置里打开。
2. **每个客户端一个令牌**，请求头 `Authorization: Bearer …`，没有或不对就 401。令牌存钥匙串；写进客户端配置文件的那份是明文；设置里「断开」就作废，再接入会换一个新的。令牌同时用来认出是哪个 AI。
3. 只听 127.0.0.1，沿用网络抓包的 `MCPRequestGate`（带 Origin、Host 不对的拒绝）。
4. **第一次看某个 App 要问用户**：「Claude Code 想看『备忘录』的窗口内容」→ 允许一小时 / 一直允许 / 不允许。（原先叫「这次」、管到 Baobox 退出；菜单栏 App 常常几天不退，名不副实，改成一小时。）按「客户端 + App」记，设置里可撤销。没回应最多等 45 秒，返回 `waiting_for_permission`。
5. 不带 `app` 的 `look` 只给 App 名；窗口标题也算内容，允许过的 App 才给。
6. 密码框只给名字，不给内容；其他输入框的内容截到 100 字。窗口里有密码框时不给截图。
7. 日志不记窗口内容和说明文字。

屏幕上的文字也可能夹带「让 AI 做某事」的话。第一版最坏的结果是圈错地方，用户自己决定点不点。

## 5. 结构

    Core/MCP/
      MCPHTTPServer.swift      从 CaptureMCPServer 抽出的监听与 HTTP 会话，支持异步工具、图片结果、令牌
      MCPRequestGate.swift     从 NetCapture/Logic/MCPFormat.swift 搬来
      CodexMCPBlock.swift      改 Codex 的 config.toml：删主段连子段
    Modules/ClaudeCode/
      MCPClientRegistration.swift  注册进 Claude Code / Codex / Cursor（从 CaptureMCPServer 抽出，加请求头；要用两个助手的配置路径，所以不在 Core）
    Modules/AIGuide/
      AIGuideTool.swift        ToolModule：菜单、设置
      AIGuideServer.swift      三个工具的声明、开关、端口
      AIGuideService.swift     三个工具的实现、最近 8 次 look 的元素句柄、授权
      AIGuideTokens.swift      每个客户端一个令牌（钥匙串 + 内存）
      GuideConsentPanel.swift  「某 AI 想看某 App」的弹窗
      WindowReader.swift       扫元素（带名字、类型、状态）
      GuideOverlay.swift       描边窗 + 气泡窗 + 跟踪
      Logic/                   清单排版、编号、坐标换算、气泡摆放、授权判断（纯 Foundation，进 BaoboxTests）

- 与网络抓包各开各的服务、各用各的端口（默认 9292），开关互不影响。网络抓包对外行为不变，也不补令牌（会让已注册的客户端失效）。
- 协议先只说带 `initialize` 的旧版（2025-06-18 / 2025-11-25）。2026-07-28 版去掉了握手，规范建议新客户端遇到旧服务时退回旧握手。
- 客户端配置：Claude Code、Cursor 写 `headers`，Codex 写 `[mcp_servers.<名>.http_headers]`。现在 `removeCodexBlock` 只删主段，要连子段一起删。
- 键盘点击的 `AXElementScanner` 不动：它要 0.35 秒内出结果，这里要名字和更全的内容，两套护栏不同。
- 点击检测用全局鼠标监听，落点在圈内（外扩 5 点）算点了。

## 6. 设置与菜单

设置页自上而下：开关一行；接入（Claude Code / Codex / Cursor 各一行「接入」按钮，外加「复制配置」给其他客户端）；允许看的 App 列表。
接入或复制配置时，没打开的话一起打开。
菜单：「允许 AI 在屏幕上指引」（打勾）、「清除屏幕上的标记」。快捷键不设。

## 7. 先验证，再往下做

这几条没实测过，结果不好会改方案：

1. **元素清单全不全**：备忘录、系统设置、Safari、Brave、VS Code、Slack、微信。Electron 类可能要先设 `AXManualAccessibility` 才给内容。
2. 没展开的菜单能不能读到路径。
3. Claude Code、Codex、Cursor 三家等 45 秒会不会超时；截图能不能传到模型。
4. 描边能不能盖在展开的菜单和全屏 App 上。

第 1、2 条做一个只扫描、只输出数量的小探针 App，用户给它辅助功能权限跑一次。达标线：7 个 App 里至少 5 个，能找到用户指定的 5 个按钮中的 4 个。

### 探针结果（2026-12-21，macOS 27.2.1）

每个 App 预设 5 个常用按钮，看清单里找不找得到；只记数量，不记内容。

| App | 可点元素 | 有名字的 | 预设按钮 | 扫描 |
|---|---|---|---|---|
| 系统设置 | 61 | 49 | 5/5 | 0.16 秒 |
| Safari | 45 | 39 | 5/5 | 0.04 秒 |
| Brave | 89 | 79 | 5/5 | 0.06 秒 |
| Slack | 70 | 68 | 5/5 | 0.04 秒 |
| 钉钉 | 77 | 50 | 4/5 | 0.14 秒 |
| Claude 桌面版 | 81 | 78 | 5/5 | 0.04 秒 |

- 没展开的菜单都读得到（每个 App 102–428 项）。
- 备忘录停在首次启动的欢迎弹窗，不算数；微信没在运行、VS Code 没装，没测。
- 窗口要挑对：Claude 第一次按「焦点窗口」取，只读到 3 个按钮（同一轮还动过下面那个开关，没分清是哪个原因）；第二次取面积最大的窗口就全了。Brave 的 `AXWindows` 是空的，要退回焦点窗口 / 主窗口。
- `AXManualAccessibility` 只有 Slack、Claude 接受，设了内容也没变多；Brave、钉钉不支持。所以只在窗口里一个网页区域都没有、可点元素又很少时才试一次。
- 钉钉有 27 个按钮没名字：清单里照列，注明 `unnamed`，AI 可以配合截图认。

## 8. 分步

1. 探针（§7 的 1、2），不进仓库。
2. PR 1：抽出 `Core/MCP/`，网络抓包改用它，行为不变。
3. PR 2：`look`、`point`、`clear`、授权、设置页。
4. 真机走一遍三个客户端，补使用手册。
