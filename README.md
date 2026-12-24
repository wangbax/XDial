# XDial

> [!NOTE]
> **使用与协作说明**：本仓库是心动公司完全内部使用的工具，仅限公司内部研发与使用，不对外提供支持，也不接受外部功能 PR。如果你有定制或二次开发需求，欢迎按 [MIT 协议](LICENSE) 自行 fork 出去修改和维护。
>
> **Notice**: This repository is maintained strictly for internal use at XD. We do not provide external support or accept external feature PRs. You are welcome to fork this repository under the [MIT License](LICENSE) for your own modifications.

macOS 菜单栏网络分流工具。场景将规则绑定到线路，统一决定 DNS 与连接出口；支持 Direct、
AnyConnect、Tailscale 及 sing-box 代理协议。iOS / tvOS 共用 Go 核心。

macOS 网络扩展版使用 Transparent Proxy 接入 TCP、UDP 和 DNS，叠加在系统现有网络之上。
ICMP 不在其接管范围内，`ping` 不经过 XDial 的规则裁决。

## macOS 个人版功能

这个 fork 还提供[本机代理构建](#xdial-本机代理构建)，可使用本机端口、系统代理或 TUN，无需 Apple 开发者团队签名。带有企业预置的构建支持[自动选择场景](#自动选择场景)，适合在办公网络和外部网络之间切换。

### 网络扩展版的线路与诊断

- 在「线路 → 添加线路 → SOCKS5」填写服务器和端口。账号和密码可同时留空，使用认证时两项都要填写。SOCKS5 本身不提供传输加密，请使用可信网络。此处设置的是出站线路，与「启动与连接」中的本机 SOCKS5 监听端口相互独立。
- 在 Profile 菜单选择「从文件导入」，打开 v2rayN 生成的 Xray `binConfigs/config.json`，勾选「仅导入线路」。支持普通 TCP SOCKS5 的扁平配置与旧版 `settings.servers`，也可导入含 `socks://` 或 `socks5://` 链接的文本文件。只读取节点，忽略其他出站协议、入站、路由和 DNS。请勿分享包含凭据的原文件。
- 如需按 AI 服务分流，再勾选「创建 AI 分流场景」，预览后保存。选择以配置名称命名的场景并连接。OpenAI 和 ChatGPT 直连，Gemini 与 Claude 相关域名使用导入的线路，其他流量默认直连。多条节点可在「线路组」中选择。域名列表可在「规则」中编辑。
- 在「线路 → AI 测速」对比直连和一条代理线路，无需接管系统网络。每个服务发出独立的 HTTPS HEAD 请求，收到响应头即计时，HTTP 错误也计入。结果不用于自动选线，也不能判断账号权限或模型可用性。
- 在「线路 → 连接日志」查看已连接场景的新连接。最近 40 条只保存在内存中，可按域名或 IP 筛选。规则编号从 1 开始，按 sing-box 编译后的顺序排列。TCP 记录建连时间和错误类别，UDP 记录路由。选线组显示路由当时的选中成员。关闭页面后清空，宿主意外退出后最多保留 5 秒。

### XDial 本机代理构建

在已配置 Go、gomobile 和 Xcode 的 Mac 上运行 `scripts/build-macos-local.sh`，生成 `build/personal/XDial.app`。安装前请备份同名应用。此构建使用本机 ad hoc 签名，支持 macOS 15 及以上版本，不安装网络扩展。默认只提供本机端口，系统代理联动需要手动开启。只有选择「TUN 模式」并授权后才会设置临时路由和 DNS。

- **代理线路**　停止代理后进入「配置 → 代理线路」。可以添加、编辑和删除多条 SOCKS5 线路及公司 VPN 网关。线路可以自行命名，点击铅笔编辑名称。点「选用」选择全局代理和 AI 分流使用的 SOCKS5 线路。改名不改变线路选择、场景绑定或已保存的凭据。正在被场景引用的线路需先替换才能删除。
- **从旧版本迁移**　在「代理线路 → 从文件导入…」选择原来的 Xray JSON 或 SOCKS5 链接文本。只导入 SOCKS5 线路，保留可用的线路名，重名时自动加序号。跳过相同地址、端口和凭据的记录，保留源文件。之后 XDial 使用自己的线路库，启动时不再读取 v2rayN。
- **本机存储**　SOCKS5 用户名和密码保存在 macOS 登录钥匙串。线路地址、场景、手填 Wi-Fi 名称、地区和自定义规则保存在当前用户的应用支持目录。公司 VPN 登录信息只在本次连接中使用。不要分享本机配置文件。
- **规则集与场景**　在「配置 → 规则集」新建域名后缀或 CIDR 网段规则。在「场景」中添加、复制、编辑或删除场景，设置 Wi-Fi、出口地区和「其他流量」的默认线路。点「添加规则」并逐条指定直连、某条 SOCKS5 或公司 VPN。按箭头调整顺序，先命中者生效。同一场景仅支持一个 VPN 网关。复制时保留规则和默认线路，重新填写匹配条件。
- 控制面板默认打开浅色「概览」。地图下方可直接启停，点「分流规则」查看域名与出口，点「控制」修改代理设置。左侧可进入分流、统计、测速和日志页。按 ⌘F 搜索当前页，从概览按 ⌘F 会直接搜索分流规则。右上角可切换明暗外观、置顶窗口或打开网络控制，右键点击外观按钮可恢复「跟随系统」。按 ⌘W 关闭面板，代理继续运行。
- 点击「停止代理」后，XDial 在后台关闭已联动的系统代理，再停止本机监听。显示「正在停止…」时仍可切换页面。若系统设置更新失败，XDial 会保留监听并提示重试。停止期间退出会等本次清理和流量保存完成。
- 「分流」按服务显示出口，展开卡片即可复制域名。搜索会自动展开匹配项。「测速」手动开始，横条使用统一刻度，比较直连与所选线路的 HTTPS 响应时间。收到 HTTP 错误也会计时，无法由此判断模型生成速度。「日志」只保留本页打开期间最近 40 条连接，按域名或 IP 筛选时同步更新 TCP 与 UDP 计数。
- 在任意页面点击左下角「控制」或右上角的侧栏按钮打开网络控制。按 Esc 或点面板外侧返回原页面。详情页右上角的图表按钮可收起流量条。
- 网络控制从右侧滑入，点击按钮、切换页面和展开分流规则都有简短反馈。复制域名成功后，复制按钮会短暂显示对勾。启用 macOS「系统设置 → 辅助功能 → 显示 → 减少动态效果」可关闭面板滑动和按钮缩放。
- 点阵地图离线绘制，标记代表自动场景检测到的直连出口地区。标记不提供设备定位或代理节点位置。手动模式或未知地区不显示标记。底图使用 [Natural Earth 公有领域数据](https://www.naturalearthdata.com/about/terms-of-use/)，可用 [生成脚本](scripts/generate-local-map.py) 重建。
- 检测到直连上传或下载时，光点沿弧线飞向当前出口，抵达后圆环向外扩散。每秒最多触发一次，空闲时恢复静态。SOCKS5 和公司 VPN 流量不会点亮直连出口。开启「减少动态效果」后仅显示静态地图。
- **菜单栏**　点击拨号盘即可查看本次流量、运行时长、直连出口、场景和线路。蓝色下载条和琥珀色上传条共用最近 60 次采样的最高速度作为满格刻度，左侧为累计流量，右侧为实时速度。青绿色条显示本次直连流量占比。点「流量统计」可查看域名和出口明细。
- 代理运行时，菜单栏和概览共用每秒一次的采样，内存中保留最近 60 个点。关闭控制面板后继续采样，重新打开即可看到近期趋势。停止代理会重置本次计数，历史统计仍保留。查看速度不会开启连接日志。
- 点击左侧「统计」或概览中的「本次流量」。可查看今天、近 7 天、近 30 天或全部保留记录的上传、下载和总量，按域名搜索或按出口筛选。统计使用 XDial 实际转发的字节数，包含经 XDial 直连的流量。绕过 XDial 的连接不计入。历史统计按出口类别汇总，「所选代理」指全局代理或 AI 分流选用的线路，「场景代理」指场景规则指定的 SOCKS5 线路。改名或换线不会把历史流量归到新名称下。
- 独立版从安装此版本后开始统计。域名、出口和字节数按小时汇总到本机数据库，约每 10 秒保存一次，关闭面板后继续统计。无法取得域名的连接归入「未识别域名」。不保存 IP 地址、端口、完整网址或请求内容。连接日志仍单独管理。
- 在「统计 → 存储」可将历史数据库上限从默认 50 MB 调整为 1–1024 MB。超限时按时间从旧到新清理，调低上限需要删除记录时会先确认。上限适用于提交后的数据库文件，写入时可能临时使用额外空间。「清空流量历史」清除全部时段和出口的记录，代理继续运行。
- 「全局代理」将进入本机端口的请求全部转给选中的 SOCKS5 上游。「AI 分流」可分别选择 OpenAI、Gemini、Claude 和其他请求的出口。停止后可切换模式。
- 控制面板打开或最小化时，点击 Dock 中的 XDial 可找回窗口。关闭面板后 Dock 图标消失，代理继续运行。点菜单栏的拨号盘，选择「打开 XDial」即可重新打开。右键点拨号盘或按住 Control 点击可直接打开原有快捷菜单，复制地址、启停代理或退出。
- 本地端口仅绑定回环地址，使用时无需认证，本机其他进程也可使用。单独配置过代理地址的应用需要自行恢复原设置。

<details>
<summary>预览日间面板（使用模拟场景和流量）</summary>

![XDial 日间面板，显示直连出口、当前场景、实时流量与 AI 分流](docs/verification/images/daylight-dashboard.jpg)

[分流规则](docs/verification/images/daylight-routes.jpg) · [流量统计](docs/verification/images/daylight-usage.jpg) · [AI 测速](docs/verification/images/daylight-speed.jpg) · [连接日志](docs/verification/images/daylight-history.jpg) · [网络控制](docs/verification/images/daylight-network.jpg)

[代理线路](docs/verification/images/daylight-lines.jpg) · [场景配置](docs/verification/images/daylight-scenes.jpg)

[菜单栏浅色预览](docs/verification/images/daylight-menu.png) · [菜单栏深色预览](docs/verification/images/daylight-menu-dark.png)

![直连出口活动示意，使用模拟流量](docs/verification/images/daylight-flow.gif)

</details>

#### 自动选择场景

若有受信任、无账号和密码的企业预置目录（移动端格式的 `Seed.json` 及 `RuleSets/manifest.json` 和配套 `.srs`），设置 `XDIAL_PRIVATE_CONFIG_DIR` 后运行同一脚本，生成仅供本人使用的 `build/personal-company/XDial.app`。请勿提交或发布私有文件、应用或构建日志。

在「网络控制」中将接入方式设为「自动」。带地区表的构建首次打开时默认选中此项。系统代理和 TUN 都支持自动切换场景，启动和停止仍由用户控制。下表展示初始公司配置。自定义场景可勾选「将匹配的 Wi-Fi 视为公司网络」，未勾选的 Wi-Fi 只影响场景选择，Gemini 和 Claude 仍按出口地区判断是否优先使用所选代理线路。

| 网络条件 | 使用的场景 | Gemini 和 Claude | OpenAI 和其他请求 |
|---|---|---|---|
| 匹配公司 Wi-Fi，出口可在新加坡或暂时未知 | 公司办公场景，无需 VPN | 所选代理线路 | 沿用公司场景 |
| 未匹配 Wi-Fi，出口在中国大陆、香港或澳门 | 地区表对应场景 | 所选代理线路 | 沿用对应场景 |
| 未匹配 Wi-Fi，出口在新加坡 | 原版海外场景 | 沿用海外场景 | 沿用海外场景 |
| 未匹配 Wi-Fi，出口在其他已识别地区 | 按地区表选取，未列出的地区使用 `*` | 沿用对应场景 | 沿用对应场景 |

- **识别公司网络**　点击「开启 Wi-Fi 自动识别」，在 macOS 中允许位置访问。XDial 优先匹配场景中的 Wi-Fi，未授权时按直连出口地区选择。只有一个公司场景时，也可在「控制」中将未登记的 Wi-Fi 设为公司网络或取消标记。这项快捷标记只保存名称的摘要。
- **确认选线**　查看「网络控制」中的场景名、匹配依据和直连出口地区。展开「分流规则」可逐个查看域名走直连、公司 VPN 还是指定代理。代理出口显示实际线路名称，可以按名称搜索。「其他请求」仅表示未命中任何规则时的默认出口。如果 IP 等条件可能改变路径，列表同时显示备选出口，实际连接以「连接日志」为准。自动模式忽略手动 AI 分流偏好。需要代理时请先配置可用的 SOCKS5 线路。
- **切换网络**　网络变化时重新检测，稳定时每 5 分钟复查一次。XDial 通过默认接口向 Apple 查询出口地区，必要时使用 Cloudflare。没有匹配到公司 Wi-Fi 且无法识别出口时，运行中的代理保留当前场景并重试。
- **国内 DNS**　在默认走 VPN 且将下载的纯 IP 名单绑定到直连的场景中，没有命中域名规则的查询会先发给本地 DNS。只有按规则应当直连的地址才会被采用。其他结果或 2 秒内未收到答复时，改用默认线路解析。本地网络因此也可能看到未命中规则的海外域名。默认直连的公司办公场景不启用这项优化。
- **登录 VPN**　新场景需要公司 VPN 时在 XDial 内登录。准备期间仍使用原场景，切换后部分长连接可能重连。登录信息仅在本次自动会话内复用，停止即清除。
- **手动选场景**　选择其他接入方式会关闭自动判断。应用记住接入方式及最近成功启动的接管方式。「公司网络」可手动选取已保存的场景，涉及 AnyConnect 时在应用内登录。开启「同时启用 AI 分流」后，三个 AI 服务优先使用各自的出口，其他流量沿用场景。关闭时只使用场景指定的线路。原版加密配置库保持独立。

#### 本机端口、系统代理和 TUN

- 启动代理后，在需要分流的应用中填写 `socks5h://127.0.0.1:5181` 或 `http://127.0.0.1:5181`。HTTP 和 HTTPS 可使用同一个 HTTP 代理地址。使用 SOCKS5 时启用代理端 DNS。只传 IP 时，AI 域名规则可能无法命中。公司场景还会检查 IP 规则，未命中时才走「其他请求」的默认出口。
- 如需由 XDial 接管系统代理，请先在 macOS 网络设置中将 HTTP、HTTPS 和 SOCKS 三项都指向同一个 XDial 本机地址，启动后打开「系统代理联动」。仅联动当前网络位置中配置匹配、无认证、未启用 PAC 或自动发现的服务。停止代理或正常退出会关闭相应开关，再次启动代理时恢复。关闭联动后可以改端口。强制结束或异常退出后，请检查系统代理开关。
- 停止代理后可切换到「TUN 模式」，再选择可用的接入方式。每次启动都需在 macOS 中授权。辅助程序只在本次会话内配置虚拟网卡、临时路由和 DNS，线路配置和凭据由普通用户进程处理。系统代理联动暂停，本机端口继续提供服务。已有更具体的路由优先，其他 VPN 可能影响接管。
- TUN 先经虚拟网卡用 UDP 和 TCP 解析 `www.apple.com`，再启用分段路由，用 `www.apple.com.cn` 验证解析和 TLS 握手。通过后才启用临时 DNS，并经系统解析器检查由 XDial 本地回答的 `xdial-tun.test`。启动检查失败或运行中连续两次本地解析检查失败会停止本次接管。检查期间连接可能短暂中断。需要恢复系统代理时，切回「系统代理」并点「启动代理」。

## AnyConnect 网关兼容性

XDial 已使用精简 User-Agent（如 `AnyConnect XDial/1.2.3 (Android)`）在
**ocserv 1.1.3 和 1.3.0** 上验证账号认证和隧道建立。Android 真机拨入 ocserv 1.1.3
生产网关后，已核对网关日志，确认 UA 完整、DeviceType 为 `Phone`。
**Cisco ASA / ASAv 尚未实测**，暂不承诺兼容。
具体 UA 格式、测试条件和限制见[网关验证记录](docs/verification/ocserv-mobile-policy.md#gateway-compatibility)。

### 平台请求头

图形客户端默认省略 `X-AnyConnect-Identifier-Platform`，不提供用户设置项，也不读取旧版开关偏好。
设备类别通过 DeviceType 发送，UA 附带已识别的运行系统名称。只有网关需要按平台下发策略时，集成方才需要在
拨号前显式调用 `SetAnyConnectPlatformHeader(true)`。Linux 和 macOS 命令行可在启动连接进程时
设置 `XDIAL_ANYCONNECT_PLATFORM_HEADER=1`，未设置或其他值均为关闭。

开启后，ocserv 可能对 iPhone、iPad 和 Android 设备改用移动端心跳和空闲超时策略。
关闭只省略该请求头，Android 与 OpenHarmony 仍可通过 UA 区分。
网关管理员可按 [ocserv 移动端策略检查](docs/verification/ocserv-mobile-policy.md) 核对配置与实际下发的参数。

## 项目

- [架构与边界](ARCHITECTURE.md)
- [产品设计](DESIGN.md)
- [构建、签名与安装](docs/agent/development-builds.md)
- [诊断接口](docs/agent/debug-server.md)
- [更新与发布](docs/agent/updates.md)

## 构建

macOS 网络扩展版构建需要 Xcode、XcodeGen、Go，以及 System Extension 签名环境。版本和依赖以
[go.mod](go.mod)、[Makefile](Makefile) 和 [macOS 工程](macos/project.yml) 为准。

| 入口 | 结果 |
|---|---|
| `scripts/build-macos-local.sh` | 构建 macOS 本机代理版，不安装或启动 |
| `scripts/build-macos-local.sh --test-lifecycle` | 使用回环监听和模拟的系统代理写入，测试启停、失败重试和退出，不改系统网络设置 |
| `make app` | 构建本地 Debug 候选，不安装或启动 |
| `make restart` | 构建、退出旧 Debug、安装并启动新 Debug，影响当前连接 |
| `make test` | Go 与补丁测试 |
| `make test-macos-transaction` | macOS 事务与构建身份测试 |
| `make release` | 正式签名、公证和归档；参数及发布关系见更新文档 |

## License

[MIT](LICENSE)
