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
