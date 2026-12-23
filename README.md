# XDial

> [!NOTE]
> **使用与协作说明**：本仓库是心动公司完全内部使用的工具，仅限公司内部研发与使用，不对外提供支持，也不接受外部功能 PR。如果你有定制或二次开发需求，欢迎按 [MIT 协议](LICENSE) 自行 fork 出去修改和维护。
>
> **Notice**: This repository is maintained strictly for internal use at XD. We do not provide external support or accept external feature PRs. You are welcome to fork this repository under the [MIT License](LICENSE) for your own modifications.

macOS 菜单栏网络分流工具。场景将规则绑定到线路，统一决定 DNS 与连接出口；支持 Direct、
AnyConnect、Tailscale 及 sing-box 代理协议。iOS / tvOS 共用 Go 核心。

macOS 使用 Transparent Proxy 接入 TCP、UDP 和 DNS，叠加在系统现有网络之上。
ICMP 不在其接管范围内，`ping` 不经过 XDial 的规则裁决。

## macOS 个人版功能

- 在「线路 → 添加线路 → SOCKS5」填写服务器和端口。账号和密码可同时留空，使用认证时两项都要填写。SOCKS5 本身不提供传输加密，请使用可信网络。此处设置的是出站线路，与「启动与连接」中的本机 SOCKS5 监听端口相互独立。
- 在 Profile 菜单选择「从文件导入」，打开 v2rayN 生成的 Xray `binConfigs/config.json`，勾选「仅导入线路」。支持普通 TCP SOCKS5 的扁平配置与旧版 `settings.servers`，也可导入含 `socks://` 或 `socks5://` 链接的文本文件。只读取节点，忽略其他出站协议、入站、路由和 DNS。请勿分享包含凭据的原文件。
- 如需按 AI 服务分流，再勾选「创建 AI 分流场景」，预览后保存。选择以配置名称命名的场景并连接。OpenAI 和 ChatGPT 直连，Gemini 与 Claude 相关域名使用导入的线路，其他流量默认直连。多条节点可在「线路组」中选择。域名列表可在「规则」中编辑。
- 在「线路 → AI 测速」对比直连和一条代理线路，无需接管系统网络。每个服务发出独立的 HTTPS HEAD 请求，收到响应头即计时，HTTP 错误也计入。结果不用于自动选线，也不能判断账号权限或模型可用性。
- 在「线路 → 连接日志」查看已连接场景的新连接。最近 40 条只保存在内存中，可按域名或 IP 筛选。规则编号从 1 开始，按 sing-box 编译后的顺序排列。TCP 记录建连时间和错误类别，UDP 记录路由。选线组显示路由当时的选中成员。关闭页面后清空，宿主意外退出后最多保留 5 秒。

### XDial 本机代理构建

在已配置 Go、gomobile 和 Xcode 的 Mac 上运行 `scripts/build-macos-local.sh`，生成 `build/personal/XDial.app`。安装前请备份同名应用。此构建使用本机 ad hoc 签名，支持 macOS 15 及以上版本，不安装网络扩展。默认只提供本机端口，系统代理联动需要手动开启。只有选择「TUN 模式」并授权后才会设置临时路由和 DNS。

- 打开时尝试从本机 v2rayN 的运行配置读取 SOCKS5 出站，也可通过「选择线路」导入文件或手动添加。保存端口、分流选择、联动的网络服务标识及显示偏好，节点凭据只在内存中使用。读取后可退出 v2rayN，重新打开 XDial 仍需保留该配置文件。更换 v2rayN 节点后需停止代理，再选「重新读取 v2rayN」。
- 控制面板中按 ⌘F 搜索当前页，展开服务可查看和复制域名。右上角可切换明暗外观、置顶窗口、收起概览或网络控制。右键点击外观按钮可恢复「跟随系统」。按 ⌘W 关闭面板，代理继续运行。
- 概览统计本次启动后经 XDial 转发的流量，仅在面板打开且显示概览时每秒采样，曲线最多保留 60 个采样点。关闭面板后累计流量和运行时长继续计算，重新打开时曲线从头绘制。查看概览不会开启连接日志。
- 「MyIP 代理」将进入本机端口的请求全部转给选中的 SOCKS5 上游。「AI 分流」可分别选择 OpenAI、Gemini、Claude 和其他请求的出口。停止后可切换模式。
- 若有受信任、无账号和密码的企业预置目录（移动端格式的 `Seed.json` 及 `RuleSets/manifest.json` 和配套 `.srs`），设置 `XDIAL_PRIVATE_CONFIG_DIR` 后运行同一脚本，生成仅供本人使用的 `build/personal-company/XDial.app`。请勿提交或发布私有文件、应用或构建日志。
- 带地区表的本机构建首次打开默认选择「自动」。优先匹配预置 Wi-Fi，其次用直连出口的两位地区代码查表，其余地区用预置的 `*` 场景。macOS 需要位置权限才能读取 Wi-Fi 名称，可在网络控制区申请。未授权时按出口地区选择。若预置中只有一个专属的免 VPN 办公场景，可在网络控制区将未登记的 Wi-Fi 设为公司网络或取消标记。本机偏好只记录名称的摘要。macOS 系统代理和 TUN 都支持自动模式，启动与停止仍由用户控制。
- 自动模式下，匹配免 VPN 的公司 Wi-Fi 场景，或直连出口在中国大陆、香港、澳门时，Gemini 和 Claude 的域名规则优先使用 MyIP。公司 Wi-Fi 匹配优先于出口地区，即使出口在新加坡或暂时查不到地区也生效。离开公司后，新加坡仍走原版海外场景。OpenAI 和其他请求沿用原版场景配置。手动模式里保存的分流选择不参与自动判断。需要 MyIP 却没有可用线路时，先补充线路再启动。
- 自动模式在网络变化后重新判断，网络稳定时每 5 分钟复查一次。通过默认接口向 Apple 查询出口地区，必要时使用 Cloudflare。检测失败不推测地区。运行中准备新场景时继续使用旧场景，切换后部分长连接可能重连。需要公司 VPN 时在 XDial 登录，本次自动会话可复用登录信息，停止即清除。选择其他接入方式会关闭自动判断，应用记住接入方式及最近成功启动的接管方式。
- 「公司网络」按预置场景连接，涉及 AnyConnect 时在应用内登录。开启「同时启用 AI 分流」后，三个 AI 服务优先使用各自的出口，其他流量沿用公司场景。关闭时无需 MyIP 线路。原版加密配置库保持独立。
- 启动代理后，在需要分流的应用中填写 `socks5h://127.0.0.1:5181` 或 `http://127.0.0.1:5181`。HTTP 和 HTTPS 可使用同一个 HTTP 代理地址。使用 SOCKS5 时启用代理端 DNS。只传 IP 的请求会使用「其他请求」的出口。
- 如需由 XDial 接管系统代理，请先在 macOS 网络设置中将 HTTP、HTTPS 和 SOCKS 三项都指向同一个 XDial 本机地址，启动后打开「系统代理联动」。仅联动当前网络位置中配置匹配、无认证、未启用 PAC 或自动发现的服务。停止代理或正常退出会关闭相应开关，再次启动代理时恢复。关闭联动后可以改端口。强制结束或异常退出后，请检查系统代理开关。
- 停止代理后可切换到「TUN 模式」，再选择 AI 分流、MyIP 或公司网络。每次启动都需在 macOS 中授权。辅助程序只在本次会话内配置虚拟网卡、临时路由和 DNS，线路配置和凭据由普通用户进程处理。系统代理联动暂停，本机端口继续提供服务。已有更具体的路由优先，其他 VPN 可能影响接管。
- TUN 先经虚拟网卡用 UDP 和 TCP 解析 `www.apple.com`，再启用分段路由，用 `www.apple.com.cn` 验证解析和 TLS 握手。通过后才启用临时 DNS，并经系统解析器检查由 XDial 本地回答的 `xdial-tun.test`。启动检查失败或运行中连续两次本地解析检查失败会停止本次接管。检查期间连接可能短暂中断。需要恢复系统代理时，切回「系统代理」并点「启动代理」。
- 控制面板打开或最小化时，点击 Dock 中的 XDial 可找回窗口。关闭面板后 Dock 图标消失，代理继续运行。点击菜单栏的拨号盘，选择「显示 XDial 控制面板」即可重新打开。
- 本地端口仅绑定回环地址，使用时无需认证，本机其他进程也可使用。「连接日志」只记录该页面打开期间的连接。单独配置过代理地址的应用需要自行恢复原设置。

## 项目

- [架构与边界](ARCHITECTURE.md)
- [产品设计](DESIGN.md)
- [构建、签名与安装](docs/agent/development-builds.md)
- [诊断接口](docs/agent/debug-server.md)
- [更新与发布](docs/agent/updates.md)

## 构建

macOS 构建需要 Xcode、XcodeGen、Go，以及 System Extension 签名环境。版本和依赖以
[go.mod](go.mod)、[Makefile](Makefile) 和 [macOS 工程](macos/project.yml) 为准。

| 入口 | 结果 |
|---|---|
| `make app` | 构建本地 Debug 候选，不安装或启动 |
| `make restart` | 构建、退出旧 Debug、安装并启动新 Debug，影响当前连接 |
| `make test` | Go 与补丁测试 |
| `make test-macos-transaction` | macOS 事务与构建身份测试 |
| `make release` | 正式签名、公证和归档；参数及发布关系见更新文档 |

## License

[MIT](LICENSE)
