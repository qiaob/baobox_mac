# AI 服务层设计

> issue #86。第一版（PR #88）是同一时间只有一个云端服务，各模块只能选「本地 / 云端」。2026-11-09 用户试用后改了需求：
> 可以接多个服务商，每个服务商下面挂多个有名字的模型；每个功能单独指定用哪个模型，在「AI」页像快捷键页那样集中配置，
> 模块自己的设置页也能改。本文按改后的需求写，PR #88 的 HTTP 客户端、钥匙串、退回本地、服务预设原样沿用。
> #85（划词助手 AI 动作）、#55（宠物 AI 对话）都建在这一层上，到时各声明一个功能即可。

## 1. 需求

- **服务商账号**：可以接任意多个，同一家也能接多个（比如公司和个人两个 Key）。每个账号存一份 Key 和地址，可以起名。
- **模型**：挂在账号下面，一个账号可以挂多个（比如 Haiku 给字幕、Sonnet 给纪要）。每个模型可以起名，下拉框里显示的就是这个名字。
- **功能**：用到模型的地方各算一个功能，由模块声明。每个功能单独选模型：
  - 翻译类（划词翻译、字幕翻译）：自动 / 系统翻译 / 离线模型 / 任一云端模型；
  - 通用类（AI 纠错、会议纪要、周报概述、听写润色）：本地模型 / 任一云端模型。
- **「AI」页**：上半部分管理服务商和模型；下半部分按模块列出所有功能，每个功能一个下拉框（同快捷键页）。模块设置页里嵌同一行，改哪边都一样。
- **默认行为不变**：翻译类默认「自动」（升级时读旧键 `translation.engine`），通用类默认本地。云端只能手动选。
- **出错退回**：云端出错（断网、超时、401/403、429、5xx、本机限额、回复被截断）时，改用同类的本地模型（已下载的话），并提示「云端不可用，已改用本地」。
- **会议纪要、周报、听写润色也能选云端**（2026-11-09 用户定）。默认仍是本地，选了云端才发，行下面写明发出去的是什么。
  这推翻了 PR #88 的「P0 只走本地」；「会议只转录、不翻译时纠错强制本地」的特例一并去掉，统一按功能表里选的走。

## 2. 分层

```
调用方（划词、字幕与同传、纠错、纪要、周报、润色）
        │  translate / generate / correctAndTranslate（参数 route: .local / .cloud(模型 id)）
        ▼
AIService（Core/AI/AIService.swift，@MainActor 单例）
  ├─ .local         → OfflineTranslator.shared（Hy-MT2，翻译）/ .corrector（Qwen3-1.7B，通用生成）
  │                    进程、下载、keep-alive 仍由 OfflineTranslator 负责
  └─ .cloud(模型 id) → AIModelStore 取「账号地址 + Key + 模型名」→ AICloudClient（URLSession async）
                       失败 → 本地（有的话），Reply.usedFallback = true

AIModelStore（Core/AI/AIModelStore.swift）：账号、模型（UserDefaults 里的 JSON）+ Key（钥匙串）
AIFeatureSettings（Core/AI/AIFeature.swift）：功能 → 选择（UserDefaults `ai.feature.<功能 id>`）
功能定义：ToolModule.aiFeatures() → [AIFeatureDefinition]（同 hotkeys()；框架不认识具体工具）

系统翻译（TranslationSession）不进服务层：框架只认挂在视图上的 `.translationTask`，会话继续挂在划词浮层和字幕条上；
`TranslationSettings.resolve(功能)` 只判断这次该用哪个引擎。
```

| 文件 | 内容 |
|---|---|
| `Core/AI/AIFeature.swift` | `AIFeature`（id、类型、旧键）、`AIEngineChoice`、`AIFeatureDefinition`（界面文案 + `AIModelAdvice`）、`AIFeatureSettings`（读写选择） |
| `Core/AI/AIRecommendation.swift` | 每个功能建议用的模型（§6.3）：按功能要什么、这台 Mac 的内存和系统版本算 |
| `Core/AI/AIModelStore.swift` | `AICloudAccount`、`AICloudModel`、增删改、配置是否完整、Key 的内存缓存 |
| `Core/AI/AIModelCatalog.swift` | 模型名下拉列表：内置常用名单 + 从服务商拉取的全部模型（§3.4） |
| `Core/AI/AICloudSettings.swift` | 服务预设 `AICloudProvider`、用量上限、`AIKeychain` |
| `Core/AI/AIService.swift` | 路由、云端公共流程（配置 → 本机限额 → 冷却 → 请求 → 退回）、`AIPrompts` |
| `Core/AI/AICloudClient.swift` | 两家的 HTTP 请求与错误归类 |
| `Settings/AISettingsView.swift` | 「AI」页：三栏（功能 / 本机模型 / 云端模型），云端栏的服务商表单 |
| `Settings/AISettingsNavigation.swift` | 三栏切换，以及「去下载」「去填写」的定位 |
| `Settings/LocalModelsPane.swift` | 本机模型栏 |
| `Settings/AIFeatureRow.swift` | 一个功能一行：模型下拉框 + 第三列（问题，或和建议比）（「AI」页和模块页共用，同 `HotkeyRow`） |
| `Settings/ModelComboBox.swift` | 模型名组合框（NSComboBox：下拉选，也能直接输入） |
| `Core/Translation/TranslationSettings.swift` | `resolve(功能)`、`TranslationEngineKind`（`.cloud(模型 id)`） |
| `Core/Translation/TranslationEngineSection.swift` | 模块设置页的翻译区块：功能行 + 说明 + 离线模型下载 |

## 3. 数据

### 3.1 服务商账号与模型

| 键 | 内容 |
|---|---|
| `ai.accounts` | JSON 数组：`{id, name, provider, baseURL}`。`provider` = `AICloudProvider` 的 rawValue；`baseURL` 空 = 该服务的默认地址 |
| `ai.models` | JSON 数组：`{id, accountID, name, model}`。`name` 空 = 显示模型名 |

- id 用 UUID 字符串。JSON 解不开或字段不对时当空列表，决不 crash。
- **Key**：钥匙串 generic password，service `com.baobox.app`、account `ai.account.<账号 id>.apiKey`，
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`（同 `ClipboardCrypto`）。不进 UserDefaults、不写日志；设置页从不回显已存的 Key，
  只显示「已保存」，可以替换、删除。启动时读进内存，请求时不再碰钥匙串。Cloudflare AI Gateway 账号在同一个位置存的是网关令牌（§4.8）。
- **新建账号**：名字默认 = 服务名，同一家第二个账号叫「服务名 2」，以此类推。新账号自动带一个模型：有默认模型的用默认模型，
  Ollama 和自定义带一个空的，让用户填。
- **配置完整**（这个模型能用）= 账号还在 + 地址像样（https、有 host；**http 只允许指向本机**——localhost、::1、127.0.0.0/8，
  否则 Key 和发出去的内容会明文经过网络，#100）+ 模型名不空 + 有 Key（或 OpenAI 兼容 / 自定义 Claude 协议的地址指向本机，如 Ollama）。
  地址是 http 又不指向本机时，设置页在地址下面说明原因（「不在这台 Mac 上的服务要用 https://」），功能行状态写「地址要用 https」。
- **删除**：删模型时，选了它的功能改回默认；删账号时连带删掉它的模型和 Key，功能同样改回默认。

### 3.2 功能与选择

| 键 | 取值 | 默认 |
|---|---|---|
| `ai.feature.<功能 id>` | `auto` / `system` / `local` / `model:<模型 id>` | 翻译类 `auto`、通用类 `local` |

- `auto`、`system` 只对翻译类有意义；`local` = 翻译类的离线模型 Hy-MT2、通用类的 Qwen3-1.7B。
- **升级兼容**：翻译类功能的新键没值时读旧键 `translation.engine`（`auto` / `system` / `offline`，`offline` 当 `local`），只读、不删、不写。
  用户什么都不改，升级后和以前一样；降级回旧版本也不坏。
- 选的模型已被删掉：按默认处理（删的时候已经清掉，这里是兜底）。选的模型配置不完整：翻译类改用离线模型（有的话），通用类改用本地；行下面标橙色提示。
- 改了选择发通知 `AIFeatureSettings.didChange`（userInfo `id`）。字幕与同传运行中收到自己的功能就重启，会话按新设置跑。

### 3.3 功能清单

| 功能 id | 模块（「AI」页分组） | 类型 | 用在 | 选云端时发出去的 | 建议（§6.3） |
|---|---|---|---|---|---|
| `selectiontranslate.translate` | 划词助手 | 翻译 | `SelectionTranslatePanel` | 选中的文字 | 自动 |
| `selectiontranslate.actions` | 划词助手 | 通用 | `SelectionAIActionArea`（润色、改写、地道英文、解释、总结、自定义动作，#85） | 点了动作的那段选中文字 | `.fastest` |
| `livetranslate.translate` | 会议 | 翻译 | `LiveTranslateTranslator`（字幕与同传、会议） | 识别出来的每一句话 | 自动 |
| `livetranslate.correct` | 会议 | 通用 | `LiveTranslateCorrector` | 识别出来的中文句子连同上文 | `.fastest` |
| `meeting.minutes` | 会议 | 通用 | `MeetingMinutesGenerator`（会后纪要、重新生成） | 整场会议的转写和速记 | `.best` |
| `meeting.weekly` | 会议 | 通用 | `MeetingWeeklyReporter` | 一周各场会议的纪要摘要 | `.best` |
| `dictation.polish` | 听写 | 通用 | `DictationPolisher` | 听写出来的文字 | `.fastest` |

字幕与同传的两个功能由会议模块声明：字幕与同传的设置区块嵌在会议页里；独立入口已删（#106），不用再挪。
功能 id 沿用 `livetranslate.*`，跟着引擎走，与哪个模块声明无关。

### 3.4 模型列表（模型名的下拉框）

2026-11-09 用户要求：各家支持的模型直接列在下拉框里，也能自己输入。

- 模型名输入框是组合框（`ModelComboBox`，NSComboBox）：可以从下拉列表里选，也能直接输入列表里没有的；打字时按列表自动补全。
- 列表来源：
  1. **服务商返回的全部模型**：账号的 Key 存好（或地址指向本机）后自动拉取。Claude 用 `GET /v1/models?limit=1000`，
     OpenAI 兼容用 `GET {base}/models`。经 Cloudflare AI Gateway 网关地址的 Claude 也是 `GET /v1/models`（网关转给 Anthropic，用网关上存的 Key，
     2026-12-08 实测返回 14 个）；Cloudflare 的 REST API 地址没有列模型的接口，不拉，直接用内置名单（§4.8）。**Ollama 返回的就是本机已安装的模型**。Gemini 的 OpenAI 兼容接口返回的 id 带 `models/` 前缀，去掉再用。
  2. **内置的常用名单**（`AICloudProvider.suggestedModels`）：没填 Key、拉取失败或服务商返回空时用。它只是起步建议，可能过时，以服务商返回的为准。
- 去掉明显不是对话模型的（名字里带 embed、tts、whisper、dall-e、moderation、audio、realtime、transcribe、image、rerank、speech 等），去重；
  内置名单里有的排前面，其余按字母排。
- 什么时候拉：展开账号时、存了 Key 后、改了地址（停手 0.5 秒后）。Key 和地址都没变、上次也拉成功了，就不重拉；「刷新列表」强制重拉。
  结果只放内存（`AIModelCatalog`），按账号存。
- 模型列表下面一行说明下拉列表的来源：服务商返回的 N 个模型 / 常用模型（保存 Key 后换成全部）/ 拉取失败的原因
  （本机服务连不上——断网、超时——时提示「Ollama / LM Studio 启动了吗？」；连上了但被拒，比如 LM Studio 开了鉴权却没填令牌，照实写原因）。

## 4. 接口与云端请求

### 4.1 AIService

```swift
enum AIRoute: Hashable { case local; case cloud(String) }   // 模型 id
AIService.shared.translate(text, to:, from:, glossary:, route:, timeout:) async throws -> Reply
AIService.shared.generate(prompt, maxTokens:, sampling:, route:, timeout:) async throws -> Reply
AIService.shared.correctAndTranslate(text, context:, to:, from:, glossary:, modelID:, timeout:) async throws -> (corrected, translation)
AIService.shared.route(for: 通用类功能) -> AIRoute          // 配置不完整的云端模型 → .local
AIService.shared.isReady(route, local: .translation / .generation) -> Bool
AIService.shared.testConnection(modelID:) async -> String?  // nil = 通了
struct Reply { text; route; usedFallback }
```

- `sampling`（温度等）只对本地生效：Claude 新版 API（`anthropic-version: 2026-10-21`）一律不收采样参数，发了会 400。
- 云端的 `maxTokens` = `min(用户上限, max(256, 调用方要的))`：调用方给本地的量很紧（纠错只给字数 ×2），云端模型可能先想再答，
  所以给点余量，但永远不超过用户在「AI」页设的上限。

### 4.2 Claude

`POST {base}/v1/messages`，请求头 `x-api-key`（经 Cloudflare AI Gateway 时换成 `cf-aig-authorization`，§4.8）、`anthropic-version: 2026-10-21`。body 里放 `model`、`max_tokens`、`system`、
`messages:[{role:user}]`，再加 `output_config.effort = "low"` 和 `thinking.type = "disabled"`（翻译、纠错要快；Haiku 5.5 在 high 档及以下可以关思考）。

- 模型不认关思考时会回 400，错误信息里提到 thinking（Opus 5.5、Sonnet 5.5 不允许关）：去掉 `thinking`、**保留** `effort: low` 再发一次。
  错误信息提到 effort / output_config 时两项都去掉再发。PR #88 两项一起去掉，换成 Opus / Sonnet 时会按默认档位带思考跑，字幕明显变慢。
- **退到哪一档记住**（`AIRetryMemory`，2026-12-09）：同一个「账号 + 地址 + 模型」下次直接从退到的那档发，不再每句先吃一次 400
  （以前用 Opus / Sonnet 时每句字幕都多一个来回）。只放内存，重启、改了地址或模型就从头试。OpenAI 兼容的换字段、去「要快」参数同样记住（§4.3）。
  代价：放宽的两条路（自定义 Claude 协议、带「要快」参数的服务）遇到任何 400 都会退档，所以一次和参数无关的 400（比如输入太长）
  也会让这个模型在这次运行里不再带「要快」参数，回复可能变慢，重启后恢复。Anthropic 自己只在认出原因时退档，没有这个问题。
- 回复只取 `type == "text"` 的块。`stop_reason == "refusal"` 当拒答；`stop_reason == "max_tokens"` 当截断（§4.5），
  不把半截译文当完整结果显示。

### 4.3 OpenAI 兼容

`POST {base}/chat/completions`，有 Key 才带 `Authorization: Bearer`（地址指向 localhost / 127.0.0.1 时可以不填 Key，Ollama 即 `http://localhost:11434/v1`）。
新一些的 OpenAI 模型只认 `max_completion_tokens`：400 里提到 `max_tokens` 就换这个字段重发。`finish_reason == "length"` 当截断
（先看它：推理模型把 token 用完时 `content` 是 null，也算截断）。各家回复的写法不完全一样，解析在 `AIOpenAIReply`（纯 Foundation，进 `BaoboxTests`）：

- `content` 一般是字符串；Mistral 开着推理时是分块数组（`thinking` 块 + `text` 块），只取 `text` 块。
- 模型列表一般是 `{"data": [{"id": …}]}`，Together 直接回数组，两种都认。

**「要快」参数**（`AICloudProvider.openAIFastExtras`，2026-12-09）：火山方舟、腾讯混元、MiniMax、阶跃这些服务的主力模型默认开着思考，
字幕、划词每次只给几百 token（§4.1），思考一开就把 token 用光、回复被截断、每句都退回本地。所以第一次请求带上各家文档里的参数：

| 服务 | 参数 | 说明 |
|---|---|---|
| 火山方舟、腾讯混元 | `thinking: {type: "disabled"}` | 关思考 |
| Mistral、Fireworks | `reasoning_effort: "none"` | 关推理（Mistral 开着推理时 `content` 是分块数组） |
| 阶跃星辰、MiniMax | `reasoning_effort: "low"` | 关不掉，调到最低档（MiniMax 默认 `max`，发 `none` 会 400） |

回 400 时按 `AIOpenAIAttempt.next` 改了再发：报错提到 `max_tokens` 换字段（参数照带），否则去掉「要快」参数（对方不认，报错写法各家不一，
不看内容）；每样只改一次，最多发三次。带着「要快」参数时 422 也这样处理（有的服务拿 422 拒不认识的字段）。改了之后的写法记在
`AIRetryMemory` 里（§4.2），同一个账号 + 地址 + 模型下次直接用，不再每句先吃一次 400。百度千帆的默认模型也开着思考，关的参数文档没写清楚，没带。
MiniMax、阶跃星辰关不掉思考：「测试连接」把截断也算通（§4.5），但字幕这类几百 token 的请求可能被思考用光、退回本地，使用手册里提醒了。

### 4.4 服务预设

添加服务商的菜单分三组：Claude（直连 / 经 Cloudflare AI Gateway）/ 预填了地址和默认模型的 OpenAI 兼容服务 / 本机 Ollama 和自定义地址
（OpenAI 兼容 / Claude 协议）。两种 Claude 和自定义 Claude 协议走 Claude 的协议（§4.2），其余都走 OpenAI 兼容协议（`AICloudProvider.api`），
差别在默认值、鉴权头（`AICloudProvider.auth`，§4.8）和「要快」参数（§4.3）；地址和模型都能改（国际站、代理、自建网关），留空就用默认。

| 服务 | 默认 Base URL | 默认模型 |
|---|---|---|
| Anthropic Claude | `https://api.anthropic.com` | `claude-haiku-5-5` |
| Cloudflare AI Gateway（Claude） | 必填：面板里的 REST API 地址（`https://api.cloudflare.com/client/v4/accounts/<账户 ID>/ai/v1/messages`）或网关地址（`https://gateway.ai.cloudflare.com/v1/<账户 ID>/<网关名>/anthropic`） | `claude-haiku-5-5`，填的是 Cloudflare 令牌（§4.8） |
| OpenAI | `https://api.openai.com/v1` | `gpt-4o-mini` |
| Google Gemini | `https://generativelanguage.googleapis.com/v1beta/openai` | `gemini-2.5-flash` |
| xAI Grok | `https://api.x.ai/v1` | `grok-4.3` |
| Mistral AI | `https://api.mistral.ai/v1` | `mistral-small-latest` |
| DeepSeek | `https://api.deepseek.com/v1` | `deepseek-chat` |
| 通义千问（阿里云百炼） | `https://dashscope.aliyuncs.com/compatible-mode/v1` | `qwen-plus` |
| Kimi（月之暗面） | `https://api.moonshot.cn/v1` | `moonshot-v1-8k` |
| 智谱 GLM | `https://open.bigmodel.cn/api/paas/v4` | `glm-4-flash` |
| 火山方舟（豆包） | `https://ark.cn-beijing.volces.com/api/v3` | `doubao-seed-2-0-mini-260428`（先在控制台开通模型服务） |
| MiniMax | `https://api.minimax.cn/v1` | `MiniMax-M3.1-Flash` |
| 百度千帆（文心） | `https://qianfan.baidubce.com/v2` | `ernie-5.5-flash-preview` |
| 腾讯混元 | `https://tokenhub.tencentmaas.com/v1`（TokenHub） | `hy4-flash`（先在控制台开通模型服务） |
| 阶跃星辰 | `https://api.stepfun.com/v1` | `step-3.5-flash` |
| OpenRouter | `https://openrouter.ai/api/v1` | `openai/gpt-4o-mini` |
| Together AI | `https://api.together.ai/v1` | `Qwen/Qwen3.5-9B` |
| Fireworks AI | `https://api.fireworks.ai/inference/v1` | `accounts/fireworks/models/glm-5p3-flash`（模型名要带前缀） |
| 硅基流动 SiliconFlow | `https://api.siliconflow.cn/v1` | `Qwen/Qwen2.5-7B-Instruct` |
| Groq | `https://api.groq.com/openai/v1` | `llama-3.1-8b-instant` |
| Ollama（本机） | `http://localhost:11434/v1` | 必填（如 `qwen2.5:7b`），不用 Key |
| LM Studio（本机） | `http://localhost:1234/v1` | 必填，不用 Key（LM Studio 开了鉴权时填它的令牌） |
| 自定义（OpenAI 兼容） | 必填 | 必填 |
| 自定义（Claude 协议） | 必填（填到 `/v1/messages` 前面那一层） | 必填（§4.9） |

- 通义千问、Kimi、MiniMax、腾讯混元、阶跃星辰默认用国内站；海外账号改成各自的国际站地址（Key 不能跨站用）。
- 2026-12-09 新加的十家（xAI 到 LM Studio）的地址、默认模型、常用模型和申请页都照各家官方文档核对过；没有 Key，没有实际调通过。
- Perplexity 没加：它带联网搜索的 Sonar 对话接口 2026-09-27 停止支持，现在维护的 OpenAI 兼容接口是不带搜索的模型聚合，和 OpenRouter 重复。
- 默认模型选的是各家响应快、便宜的那档。哪天下线了，「测试连接」会报出来，换一个新的即可。
- 有官方申请页的服务，Key 输入框下给「获取 API Key」链接；Cloudflare AI Gateway 给的是「打开 AI Gateway」（Cloudflare 面板里网关那页）。

### 4.5 错误与退回

| 错误 | 来源 | 冷却 30 秒 |
|---|---|---|
| `timeout` | `URLError.timedOut` | ✓ |
| `offline` | 其他 `URLError`（断网、DNS、连不上） | ✓ |
| `unauthorized` | 401 / 403 | ✓ |
| `throttled` | 429 | ✓ |
| `http(5xx)` | 服务端错误 | ✓ |
| `http(4xx)` / `badResponse` / `refused` / `truncated` | 只是这一句的问题 | ✗ |
| `rateLimited` | 本机每分钟上限到了（没发出去） | ✗ |
| `dailyLimit` | 本机每天上限到了（没发出去，§4.6） | ✗ |
| `notConfigured` | 模型被删了或配置不完整 | ✗ |

- 任何错误：同类本地模型已下载 → 改用本地，`usedFallback = true`；没下载 → 抛给调用方（字幕条提示「翻译出错」，划词浮层显示原因）。
- **冷却按账号算**：一个账号出了服务级错误，30 秒内用它的请求直接走本地，不让每句字幕都先等一次超时；别的账号不受影响。
  改了这个账号的地址、Key 或它下面的模型，冷却就清掉。
- 「测试连接」：发一句「Reply with the single word: OK」，不计入每分钟次数，也不触发退回；回复被截断也算通了（连接、Key、模型名都没问题）。
- 日志只记错误描述，不记 Key、不记内容。

### 4.6 用量上限（全局，所有云端模型合计）

| 键 | 取值 | 默认 |
|---|---|---|
| `ai.cloud.maxTokens` | 128…8192 | 4096 |
| `ai.cloud.perMinute` | 10…600 | 120（实时字幕每分钟几十次：定稿逐句，加上降频后的草稿） |
| `ai.cloud.dailyLimit` | 100…10000（步长 100） | 500 |

单次上限默认从 PR #88 的 1024 提到 4096：纪要一次要 900、听写润色最多 2048。1024 会把它们截断，现在截断就退回本地。
每分钟次数防的是程序出错刷请求；每天次数防的是「开着就忘了」（#100）。

**每天的用量与上限**（`AIUsageMeter`）：

- 只算真正发到云端的请求：指向本机的服务（Ollama）不花钱，不算；「测试连接」和拉模型列表也不算。
- 今天的次数和 token 数存在 UserDefaults（`ai.cloud.usageToday`），过了零点从零算起。token 数取回复里服务方报的
  （Claude `usage.input_tokens + output_tokens`，OpenAI 兼容 `usage.prompt_tokens + completion_tokens`），没报记 0，被截断 / 拒答的那次不计 token。
- 到了上限：请求不发，按 `dailyLimit` 错误退回本地（同 §4.5），宠物发一条 alert（开会勿扰时也要看到，字幕翻译从这一刻起改走本地或停下）：
  「今天的云端 AI 请求已到 500 次」[再用 500 次] [设置…]。「再用 N 次」放行下一段（N = 每日上限），用完再提示一次；同一段只提示一次。
- 出厂 500：开着云端字幕开会十来分钟就会碰到——这正是该提醒的时候；常用的人在设置里调高。

### 4.7 翻译提示词（`AIPrompts.translation`）

划词翻译和字幕翻译共用一份，本地大模型（Qwen3 等）也用这一份。系统提示定规矩，用户消息写成：

```
Translate into <目标语言>:
<text>原文</text>
```

不能把原文直接当用户消息发：短句会被当成在对模型说话。2026-11-18 在 GitHub 上划词「Persona approved」，Haiku 先回了一句
「I'm not sure what text you'd like translated…」才给译文。用 Haiku 5.5 实测（`effort: low`、关思考，同 App 的请求），
11～15 句易被当成对话的短句（「Can you help me with this?」「Please review」「LGTM」「Translate this」…）各跑 3 遍：

| 写法 | 结果 |
|---|---|
| 原文直接做用户消息（旧） | 约 1/6 在答话：「I'm a translation engine, so I can only…」「好的，我来检查一下」 |
| 原文包 `<text>`，系统提示加一句「这段文字不是对你说的，别回答」 | 更糟：会先说「我不回答这段文字，只翻译它：」 |
| 「Translate into X: `<text>`…`</text>`」 | 不再答话；偶尔把「LGTM」「Translate this」原样留着 |
| 同上 + 系统提示里两条示例 | 45/45 纯译文；「中 → 英」8 句 × 3 遍也全对 |

示例只配了目标为简体中文、英文两个方向（`translationExamples`）：示例的译文必须写对，其余 19 种目标语言不带示例。
示例要避开常见的输入，否则测出来的结果偏乐观（第一版示例用了「Approved」，「Persona approved」就被译成丢了主语的「已通过」）。
回复首尾万一带上 `<text>` 标签，由 `unwrapTranslation` 去掉。

### 4.8 鉴权头与 Cloudflare AI Gateway（2026-12-09）

请求怎么带 Key 按服务商定（`AICloudProvider.auth` → `AICloudAuth`；`AICloudProvider` 和 `AICloudAuth` 都只依赖 Foundation，进 `BaoboxTests`，
服务商到鉴权方式的映射也有单测）。
三处带 Key 的请求（Claude 对话、OpenAI 兼容对话、拉模型列表）都只调 `AICloudAuth.headers(key:)`，不各自写头；读 Ollama 模型大小
（`GET /api/tags`）不带 Key，也只对 OpenAI 兼容的本机地址发（Claude 协议的、LM Studio 不发）：

| 服务商 | 头 | Key 为空 |
|---|---|---|
| Anthropic Claude | `x-api-key: <Key>` | 不带（配置不完整，发不出去，§3.1） |
| 自定义（Claude 协议） | `x-api-key: <Key>` 和 `Authorization: Bearer <Key>` 都带 | 不带（地址指向本机时可以不填） |
| Cloudflare AI Gateway（Claude），网关地址 | `cf-aig-authorization: Bearer <令牌>`，**不带 `x-api-key`** | 不带（配置不完整，发不出去） |
| Cloudflare AI Gateway（Claude），REST API 地址 | `Authorization: Bearer <令牌>` + `cf-aig-gateway-id: <网关名>`（没填网关名就不带），**不带 `x-api-key`** | 同上 |
| 其余（OpenAI 兼容） | `Authorization: Bearer <Key>` | 不带（指向本机的服务可以不填） |

**为什么专门做一个预设**：把 Anthropic 的 Key 存在 Cloudflare AI Gateway 上（BYOK），Baobox 里只放一把网关令牌——令牌只能调这个网关，
泄露了在 Cloudflare 撤掉就行，Anthropic 的 Key 不出网关；用量、日志、限额也都在网关上看。网关开了鉴权时，请求要带
`cf-aig-authorization: Bearer <令牌>`；而且**不能带 `x-api-key`**：请求里带了服务商自己的鉴权头，网关就改用请求里的 Key，不用存着的那把
（Cloudflare 文档「BYOK」）。所以既不能用「Anthropic Claude」预设改个地址（它发的是 `x-api-key`），也不必做通用的「自定义请求头」。

- 协议照旧是 Claude 的（§4.2）：地址填到 `/anthropic` 这一层，Baobox 再拼 `/v1/messages`、`/v1/models`。Baobox 的请求原样过网关，
  2026-12-08 实测（`anthropic-version: 2026-10-21`、`effort: low`、关思考）回 200。
- 地址没有默认值，必填：每个人的账户 ID 和网关名不一样。地址末尾不是 `/anthropic`（常见的是把整条 `…/anthropic/v1/messages` 复制进来，
  或者只填到网关名）时，地址下面用橙色提示，但不拦着保存（`AICloudBaseURLHint.isCloudflareAnthropicPath`）。
- Key 一栏的占位文字、说明和链接换成网关令牌的说法；令牌只要 AI Gateway Run 权限。
- 网关回 401（没带令牌、令牌错了或被撤了）照常归为 `unauthorized`（§4.5）。
- 实测网关把当成 `x-api-key` 发的令牌也放行了（2026-12-08，文档没写），不依赖这一点。

**REST API 地址（2026-12-09）**：Cloudflare 2026-05 起推 AI REST API，面板里网关的 Overview 页现在只显示这种地址
（`api.cloudflare.com/client/v4/accounts/<账户 ID>/ai/…`，用 `cf-aig-gateway-id` 请求头选网关），旧的网关地址不显示了（没说废弃，照样能用）。
用户照面板复制「Anthropic Messages」那条，旧版本拼成 `…/ai/v1/messages/v1/messages`、令牌放在 `cf-aig-authorization` 里，回 401。
同一个预设两种地址都认，按地址自动区分（`AICloudflareREST.messagesURL`、`AICloudProvider.auth(baseURL:gateway:)`，都进 `BaoboxTests`）：

- 认面板里的完整地址，也认只填到 `/ai/v1`、`/ai` 的；请求直接发到 `…/ai/v1/messages`，不再拼路径。同域名下别的接口
  （`/ai/run`、`/ai/v1/chat/completions`）不是 Anthropic 格式，不认，地址下面提示（`AICloudBaseURLHint.isCloudflareAddress`）。
- 鉴权：`Authorization: Bearer <令牌>`，网关名放 `cf-aig-gateway-id`。令牌要有 **Workers AI Read**（`/accounts/<id>/ai/*` 都要它；
  只有 AI Gateway 权限的令牌回 401，code 10000），网关开了鉴权还要 AI Gateway Run。两项都给，两种地址就能共用一把令牌。
- 网关名：账号多一个可选字段 `gateway`（`AICloudAccount`，旧数据读出来是 nil，旧版本读到会忽略）。设置页只在 Cloudflare 填了
  REST API 地址时多显示一栏「网关」，留空就不带这个头，走账户的 default 网关——那里没存 Key，所以要填存了 Key 的那个（面板里写着
  `cf-aig-gateway-id: main` 的那个值）。
- 模型名：REST API 要「作者/模型」、版本号用点（`anthropic/claude-haiku-5.5`）。没带「作者/」的 Claude 模型名发出前改写
  （`AICloudflareREST.modelName`：`claude-haiku-5-5` → `anthropic/claude-haiku-5.5`，末尾的日期去掉），带了的原样发。这样内置名单、
  用户以前加的模型不用改，换地址也不用改模型。
- 没有列模型的接口（文档只列了 `/ai/run`、`/ai/v1/chat/completions`、`/ai/v1/responses`、`/ai/v1/messages`），不拉，下拉列表用内置名单。
- 「要快」参数照 Anthropic 直连处理（不放宽重试）：Cloudflare 模型页的示例本身就带 `thinking`、`output_config.effort`。
- 错误回复是 api.cloudflare.com 的 v4 外壳 `{"success": false, "errors": [{"code", "message"}]}`，`AICloudErrorBody` 认得。
- 用不用网关上存的 Key：Cloudflare 文档写的凭据顺序是「请求里带的服务商 Key → 网关上存的 Key（default 别名）→ Unified Billing（预充的 credits）」，
  没明说 REST API 也是这样。2026-12-09 实测：同一个请求加上 `cf-aig-no-wholesale: true`（不许退到 Unified Billing）照样 200，
  所以存了 Key 的网关用的就是存的那把。没存 Key 的网关（比如网关名留空走的 default）会走 Unified Billing；想确保只用自己的 Key，
  在网关上打开「Require provider credentials」。
- 2026-12-09 实测（`main` 网关，令牌 AI Gateway Run + Workers AI Read）：面板地址 + `claude-haiku-5-5` 通，`thinking: disabled` 与
  `effort: low` 都收（没退档）；只填到 `/ai`、直接写 `anthropic/claude-haiku-5.5` 也通；Opus 5.5 不让关思考，退到只带 effort 那档后通；
  网关名写错回 400「Please configure AI Gateway in the Cloudflare dashboard」，模型名不对回 404「Model not found: …」，都显示出原因；
  令牌错回 401；同一把令牌走网关地址也照样通。回复体就是 Anthropic 的原样（`model` 回的是 `claude-haiku-5-5`）。

### 4.9 自定义（Claude 协议）（2026-12-09）

和「自定义（OpenAI 兼容）」并列，接任何说 Claude 协议（Anthropic Messages API）的接口：别家给 Claude Code 用的接口
（DeepSeek、Kimi、智谱、MiniMax、通义千问、火山方舟都有，地址见使用手册）、LiteLLM 这类代理、公司网关。以前只能拿「Anthropic Claude」改地址凑合：名字、默认模型、常用模型列表、
「获取 API Key」链接都是 Anthropic 的，很难想到能这样用。

- 地址、模型都必填，没有内置的常用模型；对方支持 `GET /v1/models` 时，存了 Key 自动拉列表（§3.4），拉不到就自己输入。
- Key 在 `x-api-key` 和 `Authorization: Bearer` 里各带一份（§4.8）：别家接口认的不一样，火山方舟文档只写了 `x-api-key`，
  Kimi 只写了 Bearer（Claude Code 的 `ANTHROPIC_AUTH_TOKEN`），都是发给同一个地址。地址指向本机时可以不填 Key（`AICloudSettings.keyOptional`）。
- **重试放宽**（`AICloudProvider.lenientClaudeRetry` → `AIClaudeTuning.next(lenient:)`）：Baobox 的 Claude 请求带 `effort: low` 和关思考（§4.2），
  别家接口不一定认，报错的写法也各不一样。所以这一项回 400 时，报错里认出 thinking 照旧只去掉 thinking，其余（认不出原因）
  都去掉这两项再发一次；最多发三次（`fast → effortOnly → plain`），`plain` 再 400 就照常报错。422 也这样处理（FastAPI 一类的代理拿 422
  拒不认识的字段）。退到的那档记住（`AIRetryMemory`，§4.2）：配置错了（比如模型名不对）时也只在第一次多发，之后每次一个请求。
  Anthropic 自己（直连或经 Cloudflare）报错写得清楚，不放宽，免得真错（比如 `max_tokens` 太大）也多发一次。
- 地址填到 `/v1/messages` 前面那一层。末尾是 `/v1`、`/v1/messages` 或 `/messages` 时在地址下面橙色提示（拼出来是 `…/v1/v1/messages`，
  多半是照 OpenAI 兼容的习惯填到了 `/v1`），不拦着保存（`AICloudBaseURLHint.includesClaudeEndpoint`）；「Anthropic Claude」改了地址时同样提示。

## 5. 各调用方

### 5.1 翻译引擎解析（`TranslationSettings.resolve(功能)`）

| 选择 | 结果 |
|---|---|
| `auto` | macOS 15+ 用系统翻译，否则离线模型（已下载的话）；系统翻译不支持这对语言或失败时也改用离线模型（同以前） |
| `system` | 系统翻译（macOS 15+），否则没有可用引擎 |
| `local` | 离线模型（已下载的话） |
| `model:<id>` | 配置完整 → `.cloud(id)`；不完整 → 离线模型（已下载的话） |

都不可用时按「没有可用引擎」处理（给下载入口），同以前。系统翻译失败退回离线模型只在 `auto` 下发生；云端失败的退回在 `AIService` 里做。

### 5.2 实时字幕走云端的节奏（沿用 PR #88）

- **定稿**照常逐句翻，超时 4 秒；超时的那一句由 `AIService` 改用本地译文，不卡住后面的句子。
- **草稿降频**：两次云端草稿之间至少隔 2 秒，超时 3 秒。等待期间来了定稿先翻定稿，草稿被更新的替换掉也正好。
- 云端时不让本地翻译模型常驻（不白占 1 GB 内存），真要退回本地时再加载，之后照常空闲 10 分钟才退出。
  所以第一次退回本地会停顿几秒（加载模型），这是取舍，不是故障。
- 字幕条状态行显示「云端：<模型名>」；第一次退回本地时提示「云端不可用，已改用本地」（每次会话提示一次）。翻译和纠错退回本地都会触发这个提示。

### 5.3 AI 纠错与「纠错 + 翻译」合一

- 纠错用 `livetranslate.correct` 选的模型，会议只转录时也一样（特例已去掉，§1）。
- 纠错和字幕翻译**选的是同一个云端模型**时，纠错请求带上目标语言，一条提示词「先改识别错字再翻译」，回一行 JSON
  `{"corrected", "translation"}`，少一次往返；译文直接落到这一单元，不再进翻译队列。两边选的不是同一个模型就各走各的。
- 待纠正的是简体中文（`from:` 传这一单元的语言）时，纠错那条要求「一律用简体中文输出，繁体字改成对应的简体字」，本地纠错
  同一句（`AIPrompts.simplifiedChineseRule`，2026-11-11：转录里出现了繁体字「閒」）；别的语言不加。
- 合一请求失败或 JSON 解析不了 → 照旧只纠错（会退回本地），译文交给翻译队列。纠正结果被 `accept` 判成「在改写」没采用时，
  译文是照改写后的句子翻的，也丢掉，交给翻译队列按原文翻。
- 走本地时纠错模型照旧常驻；云端时不常驻。「纠错模型还在加载就先不纠、直接翻」只对本地生效。

### 5.4 纪要、周报、润色

- 纪要（会后自动生成、会议库里重新生成）用 `meeting.minutes`，周报概述用 `meeting.weekly`，听写润色用 `dictation.polish`。
- 「能不能生成」按选的那条路判断：云端模型配置完整就能，不要求下载本地模型；本地则要求已下载（同以前）。
- 云端超时：纪要每段 120 秒、周报 60 秒；听写润色仍是总共最多等 8 秒，到点就上原文（同以前）。
- 会议文档的「数据不出本机」改成「默认不出本机，在「AI」页给会议纪要选了云端模型才会发」。

### 5.5 本地模型常驻（keep-alive）

`beginLocalKeepAlive` 会顺带把本地模型加载起来，所以**只在走本地时**调用（字幕翻译、纠错、纪要、周报、听写预热都一样）；
走云端时不加载，出错退回时才现加载。成对调用：开始时记下有没有 begin，结束时只 end 自己 begin 过的。

## 6. 设置页

### 6.1 「AI」页：三栏（2026-11-09 用户要求「设置本身就是功能引导」）

位置在侧边栏「通用 / 快捷键」之后（id `ai`）。顶部一个分段切换（`AISettingsNavigation.pane`），新手进来先看到第一栏：

1. **功能**（默认）：一句说明（本机免费、内容不出这台 Mac；云端效果更好，但按量付费、内容会发给服务商）。然后按工具分组（同快捷键页），
   每个功能一行 `AIFeatureRow`（§6.2），每个功能建议用哪个模型也写在这一行（§6.3）。最下面「用量上限与隐私」默认收起：
   标题右边一直显示今天的用量（「今天 123 次 · 4.5k token」，到上限变橙色），展开是每天次数上限（到上限时旁边一个「再用 N 次」）、
   每分钟次数上限、单次回复上限（都是所有云端模型合计）、隐私说明，以及现在会发出去什么——每个选了能用的云端模型的功能一行
   「字幕翻译：会把识别出来的每一句话发给「Anthropic Claude」。」，没有就写「现在没有功能用云端模型」。
2. **本机模型**（docs/local-models/DESIGN.md）：只管模型——这台 Mac 的内存和磁盘、已装的模型（启动 / 停止、开机自启、删除）、
   添加模型（下拉框按内存分「这台 Mac 跑得动 / 能跑，但很占内存 / 内存不够」，最后一项「自定义（粘贴 Hugging Face 链接）…」）。
   这里不推荐模型：2026-11-09 用户定「本地模型那里正经做模型管理就行，模型推荐是和功能绑定的」，原来的「怎么选」挪到了功能栏。
3. **云端模型**：一句说明（效果更好、不占本机内存，但要 Key、按量付费、内容会发给服务商），然后「服务商」：
   每个账号一行可展开（`TappableDisclosure`，双击只算一下），收起时显示名字、服务名、Key 状态和模型数。
   展开后每行左边是固定宽度的标签（名字 / 地址 / API Key / 模型）、右边占满剩余宽度，说明文字都在右边左对齐：
   - 名字、地址（留空用默认）、API Key（加上保存和删除按钮，「获取 API Key」链接）；
   - 模型：列标题「显示名称 / 模型名」，每个模型一行：显示名称（留空显示模型名）、模型名（组合框，下拉选或直接输入）、「测试」、删除；
     行下面小字显示 Ollama 模型大小（太大标橙色、测试前先确认）、测试结果和「用在：划词翻译、字幕翻译」；
     下面是「添加模型」「刷新列表」和下拉列表的来源说明（§3.4）；
   - 最下面靠右是「删除这个服务商…」（删之前确认，提示用到它的功能会改回默认）。

   最下面是「添加服务商」菜单（三组，§4.4），新加的账号自动展开。文本框随输入保存，不用另外点保存（Key 除外）。

**跳转**：功能行上的「去下载」→ 切到本机模型栏，把那个模型选进「添加模型」并滚过去；「去填写」→ 切到云端模型栏，展开那个服务商。
工具设置页里的同一行也一样（先切到「AI」页）。

### 6.2 `AIFeatureRow`（「AI」页和工具设置页共用）

一行三列：**功能名**（固定宽度）| **下拉框**（固定宽度、靠左，显示「模型 · 来源」）| **一句话**；右边最多一个按钮，各行的按钮都靠右对齐。
2026-11-09 用户看了「每行下面再加一行建议」的设计图说「有些乱」，改成现在这样：一行只说一件事，没事的行保持干净。

- **功能名用短名**（`AIFeatureDefinition.shortTitle`，#94）：行在工具的分组下面，分组标题已经写了是哪个工具。
  中文只有「划词助手 AI 动作」→「AI 动作」；英文 Captions / Correction / Minutes / Weekly / Translation / AI Actions / Polish。
  跨工具的列表（云端模型栏的「用在：…」、「用量上限与隐私」的发送清单）仍写全名，免得几个「翻译」分不清。
- 英文建议压成「Try Qwen3-8B: best quality」（理由 best quality / fastest / fits this Mac / free / free, fast），
  加上「Switch」一行放得下（按设置窗口 860 宽渲染核对过，中英文都不折行）。

- 下拉框选项：翻译类先列「自动（系统翻译）」或「自动（本机 Hy-MT2-1.8B）」（写清这台 Mac 上实际用什么）和「系统翻译」；
  然后「本机」一组（「Qwen3-8B · 本机」，没下载的标「未下载」，docs/local-models/DESIGN.md §5）；后面每个账号一组（「Haiku · Anthropic Claude」，
  配置不完整的标「未配置」）。
- 第三列按顺序挑一件说：
  1. **选的这个现在用不了**：橙色 ⚠「还没下载」「缺 API Key」「地址不对」「没填模型名」「需要 macOS 15」；能处理的带按钮——
     本地模型没下载 →「去下载」，云端模型配置不完整 →「去填写」。下载中 / 校验中是灰色「下载中 42%」，没有按钮。
  2. **用的就是建议的模型**（§6.3）：灰色「✓ 建议的模型」，没有按钮。
  3. **用的不是建议的**：「建议 Qwen3-8B：本机写得最好」（模型名正常色，其余灰），右边「改用」，点了就换成建议的那个
     （没下载的话这一行随即变成「还没下载」+「去下载」）。
  能用时不再写「✓ 可以用」——没有警告就是能用。鼠标停在第 2、3 种上能看到完整理由（`AIRecommendation.detail`）。
- 「会把<发出去的内容>发给<账号名>」不再挂在每一行下面，挪进「用量上限与隐私」（§6.1）。
- 工具设置页的行多一个「AI 设置…」，跳到「AI」页的功能栏。
- 嵌进工具设置页的位置：划词助手、字幕与同传的翻译区块（`TranslationEngineSection`，离线模型下载行仍留在工具页）；
  字幕与同传的纠错区块；会议的记录区块（纪要、周报）；听写的润色区块。

### 6.3 每个功能建议用的模型（`AIRecommendation`）

2026-11-09 用户定：模型推荐和功能绑定，写在功能栏，不写在本机模型栏。每个功能在声明时给出它要什么（`AIFeatureDefinition.advice`），
建议按这个、这台 Mac 的内存（docs/local-models/DESIGN.md §3）和系统版本算，只在 Qwen3 里挑（提示词按它调过）：

| 功能要什么 | 建议 | 理由（第三列） | 用在 |
|---|---|---|---|
| 翻译类（不看 `advice`） | 「自动」：macOS 15 起是系统翻译，否则就是本机 Hy-MT2-1.8B | 系统自带，免费 / 免费又快 | 划词翻译、字幕翻译 |
| `.fastest` 要快 | Qwen3-1.7B（`.local`） | 最快 | AI 纠错（每句要一秒内）、AI 润色（等着字上屏，最多等 8 秒） |
| `.best` 要写得好 | 跑得动的最大的 Qwen3（`LocalModels.bestFitting`，16 GB 上是 Qwen3-8B）；跑不动更大的就是 1.7B | 本机写得最好 / 内存只够它 | 会议纪要、周报概述 |

- 理由只说建议的模型本身好在哪，**不跟现在用的比**：现在用的可能是云端模型，「写得更好」就不对了。
- AI 润色以前（「怎么选」那一版）和纪要一起建议跑得动的最大的；分开以后改成最快的：润色最多等 8 秒就上原文，8B 比 1.7B 慢好几倍，
  长一点的句子可能等不到。这是估算，没有实测。
- 「用的就是它」按选择比：没有系统翻译的 Mac 上「自动」实际就是 Hy-MT2，所以选「自动」或「Hy-MT2-1.8B · 本机」都算。

## 7. 升级与兼容

- 已发布版本只有一个旧键 `translation.engine`，作为两个翻译功能的默认值读取（§3.2）。
- PR #88 的设置没发布过，**不迁移**：`ai.cloud.provider`、`ai.cloud.<前缀>.model` / `.baseURL`、`selectiontranslate.engine`、
  `livetranslate.engine`、`livetranslate.correctionEngine`，以及钥匙串里的 `ai.cloud.<服务>.apiKey`。装过 PR #88 构建的人要在新的「AI」页重填一次 Key。
- 2026-12-09 新加的服务类型（`cloudflareAnthropic`、`anthropicCompatible`、`xai` … `lmstudio`）只加不改，已有账号存的 rawValue 不变。
  退回旧版本时，旧版认不出这些 rawValue，按「自定义（OpenAI 兼容）」处理（`AICloudAccount.kind`）：地址留空的预设在旧版里配置不完整、
  不发请求；填了地址的（Cloudflare、自定义 Claude 协议）会按 OpenAI 兼容协议发到 `…/chat/completions`，请求失败后退回本地。
  注意 Cloudflare 账号在旧版里会把网关令牌放进 `Authorization: Bearer` 发给网关（网关没开鉴权时可能原样转给 Anthropic）；
  退回旧版前先删掉这个账号。

## 8. 不做 / P1

- ~~一键部署本地大模型~~：2026-11-09 用户提前要做，已做，见 docs/local-models/DESIGN.md（没有做成服务商，直接作为「本机」一组进功能下拉框）。
- 云端流式输出（#55 的对话、#85 的长回答要用）。
- 用量统计：按功能记请求数和 token，在「AI」页里看。
- 按功能或按模型单独设上限。
- 字幕草稿和定稿分别选模型（两边译文风格不一样，草稿换成定稿时整句会闪一下，见 PR #88 的取舍）。
- 从服务商自动拉取模型列表（现在手填模型名，「测试连接」验证）。
- 通用的「自定义请求头」：Cloudflare AI Gateway 做成了专门的预设（§4.8），别的网关有需要再说。
- 经 Cloudflare AI Gateway 调 OpenAI 兼容服务（`…/openai`、`…/compat` 等）：BYOK 时同样要换鉴权头，目前只做了 Claude 这一条。
- 网关开了鉴权、Anthropic 的 Key 又不存在网关上（两个头都要带）：这种用法 Key 还是在本机，不如直接用「Anthropic Claude」预设。
