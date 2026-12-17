# 路由追踪（traceroute / tracert）

网络工具窗口的第五页「路由」：从这台 Mac 到一个目标，一跳一跳列出途经的路由器、每跳的延迟，
可选查每一跳的归属（国家 · 运营商 / ASN）。2026-12-17 提出，方案经本人确认（归属默认查）。

## 1. 放在哪

- 窗口分段：IP 检测 | 测速 | 诊断 | **路由** | 端口（`NetCheckPage.trace`）。
- 诊断页诊断完一个目标，标题行多一个「追踪路由」按钮：带着这个目标的 host 跳到路由页并开始。
- 快速入口：命令「路由追踪」（关键字 traceroute / tracert / mtr / 路由 / 追踪）打开路由页；
  输入像域名或网址时出现文字动作「追踪路由」（`netcheck.traceTarget`，优先级低于「诊断」）。
- 菜单不加项（菜单保持精简，操作在窗口里）。
- 关窗口 / 退出 App 时停。

## 2. 怎么跑

用系统自带的 `/usr/sbin/traceroute`（IPv6 用 `/usr/sbin/traceroute6`）。两者都是 setuid root
（`-r-sr-xr-x root wheel`），普通进程直接起就行，不用管理员权限、不装辅助程序、不自己开原始套接字。
发信号停它没问题：它的 real uid 是用户自己，开完套接字就降权。

参数固定（`NetTracePlan`）：

| 参数 | 值 | 说明 |
|---|---|---|
| `-n` | | 不让它反查（它是逐个同步反查，会把一跳卡好几秒）；主机名我们自己在后台并发查 |
| `-q 3` | 每跳 3 次 | 同 Windows tracert |
| `-w 2` | 每次等 2 秒 | |
| `-m 30` | 最多 30 跳 | |
| `-I` | 探测方式选 ICMP 时 | 默认 ICMP（路由器回得更多，同 tracert）；可切 UDP（traceroute 默认） |

目标解析（`NetTraceLogic.target`）：裸 IP 直接用 —— 包括不带方括号的 IPv6（`2606:4700:4700::1111`，诊断页的 `NetDiagLogic.parseTarget` 不收它）；
其余过 `NetDiagLogic.parseTarget`（域名、网址、`host:port`、`[IPv6]:port`），取 host。
IP 字面量直接用；域名由我们自己 `getaddrinfo`，**有 IPv4 用 IPv4**，只有 IPv6 才走 `traceroute6`
—— 很多网络有 AAAA 但没有 IPv6 路由，优先 IPv6 会直接失败。把解析出的 IP 交给 traceroute，界面上写「example.com (1.2.3.4)」。

输出逐行读（实测经管道也是每跳一行即时写出，2026-12-17）。stdout 是跳，stderr 是表头
（`traceroute to …`）和错误（`unknown host`、`connect: No route to host`），只留末尾几行作失败原因。

## 3. 解析（`Logic/NetTraceLogic.swift`，纯 Foundation，进 BaoboxTests）

`-n` 下的行：

```
 1  * * *
 5  165.21.193.22  8.881 ms *  8.654 ms
13  172.69.117.39  7.783 ms
    172.69.117.60  8.086 ms  7.430 ms
 4  10.0.0.1  3.1 ms !H  3.0 ms !H  *
```

- 行首是整数 = 新的一跳；行首是地址或 `*`（缩进的续行）= 同一跳换了地址（负载均衡），或者被下面的错误文字挤到下一行的探测，接到上一跳。
- 发包失败（目标在本网段却不在线等）时，traceroute 会把 `traceroute: wrote 172.25.110.254 48 chars, ret=-1` 直接写进 stdout、
  夹在一跳中间（2026-12-17 实测，traceroute6 同样格式），先把这段去掉再解析；不去掉的话这几跳记不满 3 次探测、
  「连续不回就停」永远不触发，要白转约 3 分钟。stderr 里的原因（`sendto: Host is down`）在没到达时写在状态行下面。
- 逐个 token：`*` = 一次超时；IP = 之后的回复都来自它；`<数字>` 后跟 `ms` = 一次回复；`!` 开头 = 挂在上一次回复上的标记
  （`!H` 主机不可达、`!N` 网络不可达、`!X` / `!Z` 被管理禁止……），原样显示。
- 一跳 = 有序的探测列表（每次：地址或超时、延迟、标记）。由此算：去重后的地址（按出现顺序）、平均 / 最好 / 最差、超时次数、是否全超时。
- 到达：某一跳的地址里有目标 IP。
- 跨分片的行拼接也在这里（`NetTraceLineBuffer`：攒字节，按 `\n` 切出完整行，结束时冲掉最后半行）。

**连续不回就停**：末尾连续 6 跳全超时，就结束进程，写「后面连续 6 跳都没有回应，已停止」。
目标不回 ICMP 时（很常见），否则要白等到 30 跳、每跳 6 秒。门槛的依据：2026-12-17 本机追 github.com，
第 12–15 跳连续 4 跳不回、第 16 跳到达 —— 5 就贴着边了，取 6 留一跳余量。

## 4. 每一跳显示什么

| 跳 | 地址 / 主机名 / 归属 | 3 次延迟 | 平均 |
|---|---|---|---|

- 地址等宽字体；下面一行小字：反查到的主机名、归属（国家 · 运营商 · AS 号）。一跳多个地址就竖着列几组。
- 非公网地址标「内网」，不外查（`NetTraceLogic.isLocal`）：`NetCheckLogic.isPublic` 为假的（局域网、运营商 NAT 100.64/10、
  Fake-IP 198.18/15……），再加上路由器上常见、IP 检测那边没收的几段：192.0.0.0/24（DS-Lite / 464XLAT）、fec0::/10，
  以及内嵌 IPv4 的 IPv6（NAT64 `64:ff9b::/96`、6to4 `2002::/16`、`::a.b.c.d`）按里面的 IPv4 判断。只在路由追踪里用，不改 IP 检测的口径。
- 延迟：`5.7  6.1  *`，带标记的写在数字后；平均只算回复了的。全超时的一跳整行灰色 `* * *`，写「无回应」。
- 顶部状态行：进行中「正在追踪 example.com (1.2.3.4)… 第 N 跳」；结束后「已到达，共 N 跳」/「30 跳内未到达」/
  「未到达目标，traceroute 在第 N 跳停了」（它自己提前停：收到 `!H` / `!N` 这类不可达）/
  「后面连续 6 跳都没有回应，已停止」/「已停止」/ 失败原因（traceroute 的 stderr 原文，如 `connect: No route to host`）。
- 点停止时进程恰好已经自己退出：按实际结果收尾，不写成「已停止」。
- 「复制」：复制成文本（一跳一行，含主机名与归属）。

## 5. 主机名与归属

- **主机名**：每个新地址在后台 `getnameinfo(NI_NAMEREQD)`，回来就填上；查不到不显示。走系统 DNS 的反查（PTR），
  和平时上网用的是同一个 DNS，不经过 ipapi.is；「查归属」开关不管它。
- **归属**：页面上一个开关「查每一跳的归属（发给 ipapi.is）」，**默认开**（`netcheck.trace.lookupOwner`）。
  只查公网地址；同一个地址一次追踪只查一次；同时最多 3 个请求。用 IP 检测那一套（`NetCheckEngine.lookup`，
  钥匙串里有 ipapi.is 的 key 就带上）。查失败就空着，不报错。
  追踪过程中关掉：不再发新的；追踪结束后打开：把已有的公网地址补查。点「停止」：已经出来的跳照样查完；
  关窗口 / 退出 App：排着还没发的不发了。
- 隐私：途经的公网路由器地址会发给 ipapi.is（IP 检测页本来就把出口 IP 发给它）。到达的那一跳就是目标，
  所以目标的公网地址也会查（看「目标是谁家的」本身有用）；开关关掉就都不发。

## 6. VPN / 代理

- 系统代理（HTTP / SOCKS）对路由追踪**没有影响**：traceroute 发的是 ICMP / UDP 原始包，不走代理。
- TUN 模式的 VPN / 代理会接管：看到的是隧道出口那边的线路，你本地宽带那一段被隧道包住、不出现。状态行下面给一行提示，
  按顺序认（不做别的处理）：
  1. **Tailscale 出口节点**：第一个回复的路由器反查到 `*.ts.net` →「走的是 Tailscale 出口节点 <机器名>：看到的是出口节点那边的线路……」。
  2. **隧道网卡**：开始追踪时 `route -n get <目标 IP>`（只读本机路由表），出口网卡是 `utun*` / `ipsec*` / `ppp*` / `tun*` / `tap*`
     →「去这个目标的流量走隧道网卡 utun5（VPN / 代理的 TUN 模式）……」。Tailscale、WireGuard、各家 VPN、Clash / Surge 增强模式都在这里。
  3. **Fake-IP**：目标被解析成 198.18.0.0/15，或第一跳是 198.18.x →「这台 Mac 开着 TUN 模式的 VPN / 代理……」。
  2026-12-17 实测：开着 Tailscale 出口节点时第一跳是 `100.64.65.186`（`tailscale-exit-stg-1b.….ts.net`），出口网卡 `utun5`；
  原先只认 Fake-IP，没给提示。
- **11.0.0.0/8**：登记在美国国防部（AS749），但很多云厂商拿它当机房内部地址（上面那次，出口节点后面 2–5 跳都是 11.x）。
  ipapi.is 给的是登记信息，归属后面加小字「登记在美国国防部，常被云厂商当内部地址用」。

## 7. 代码

| 文件 | 内容 |
|---|---|
| `Logic/NetTraceLogic.swift` | 计划与参数、行缓冲、逐行解析成跳、到达 / 连续无回应判断、TUN 提示判断、复制文本 |
| `NetTraceSession.swift` | `NetTraceSession`（@MainActor）：起停进程、解析、主机名、归属；目标解析 |
| `NetCheckTraceView.swift` | 路由页 |
| `NetCheckWindow.swift` / `NetCheckTool.swift` / `NetCheckDiagView.swift` | 加页、快速入口、诊断页按钮、关窗口 / 退出时停 |
| `Tests/NetCheck/NetTraceLogicTests.swift` | 用 2026-12-17 本机真实输出做样例 |

文案 `netcheck.trace.*`，进 `Localizable.xcstrings`（en + zh-Hans）。
