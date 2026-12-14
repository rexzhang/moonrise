# MoonRise

<p align="center"><img src="assets/brand/logo/moonrise-icon-256.png" width="128" alt="MoonRise"></p>

[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-1B2A4A)](https://github.com/rexzhang/moonrise)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white)](https://github.com/rexzhang/moonrise)
[![License](https://img.shields.io/badge/license-MPL--2.0-2E7D32)](https://github.com/rexzhang/moonrise)

仓库：https://github.com/rexzhang/moonrise

将任意支持 Moonlight 的设备变成 Mac 的扩展屏，包括但不限于 iPad/iPhone/Mac，支持 HiDPI；接收端 Retina 面板 1:1 像素映射。

MoonRise 是一款菜单栏应用：在 host 上创建 HiDPI 虚拟屏幕（默认 2560×1600@60，可逐屏自定义），每块屏绑定一个由 App 托管的独立 Sunshine 实例（独立 conf/端口/凭据，端口从 48089 起），自动捕获串流；Moon 端用 Moonlight 全屏显示，文字与原生同样锐利。App 在则屏在，退出即销毁全部虚拟屏并停止全部受管实例。你自己的 Sunshine（默认端口 47989）可继续独立运行，MoonRise 不托管它；需要时可在设置 → Sunshine 页手动扫描，逐进程确认后结束非受管 Sunshine 进程。

核心特性：

- HiDPI 虚拟屏：逻辑分辨率 + 像素模式双层声明，Moon 的 Retina 面板 1:1 像素映射，显示锐度与原生屏一致
- 1-N 块扩展屏：逐屏规格（分辨率 / 刷新率 / HiDPI）与启用开关，多台 Moonlight 客户端可同时各连一块屏
- 全托管串流：Sunshine 官方包在 App 内一键获取，全部实例作为子进程运行（独立端口/凭据/数据目录），无需手动配置，与独立 Sunshine 互不干扰
- App 内配对：点「配对…」输入客户端显示的 PIN 即完成，无需登录 Sunshine 管理界面；配对通道按屏证书校验，不向身份不符的端口发送凭据

Moon 端推荐 Moonlight macOS Enhanced（原生客户端），详见 docs/install.md。

## 快速开始

推荐方式——把仓库网址交给 AI agent，由它辅导你完成部署：

1. 把本仓库网址粘贴给**能在你本机执行命令的 AI agent**（如 Claude Code 终端）：
   > 帮我部署 MoonRise 到本机：https://github.com/rexzhang/moonrise
2. agent 会按仓库内的部署手册（docs/agent-deploy.md）核查环境、执行签名与安装、辅导你完成系统内的授权与连接设置，并在每一步给出验证锚点

不使用 AI agent？手动部署与全部细节见 docs/install.md（安装 → 首次设置 → 连接）。

也可直接下载发行版：GitHub Releases 提供 Universal App（`MoonRise-vX.Y.Z-macOS-universal.zip` 与同名 `.sha256`），校验后解压到 /Applications 即可。发行版由 CI 用与本机安装相同的固定自签名 `MoonRiseSelfSign` 签署，不是 Apple 公证应用：首次打开可能被 Gatekeeper 拦截，右键 App 选「打开」，或执行 `xattr -dr com.apple.quarantine /Applications/MoonRise.app`。发行版与源码安装共用同一签名身份，两侧切换不改变屏幕捕获与辅助功能授权。

## 文档

| 文档 | 内容 |
|---|---|
| docs/agent-deploy.md | AI agent 辅导部署手册：前提核查、六阶段流程、验证锚点、故障映射（agent 主读） |
| docs/install.md | 完整参考：安装、首次设置、界面导览、配对、多扩展屏、卸载 |
| docs/troubleshooting.md | 症状 → 对策排障索引 |
| docs/development.md | 构建、测试、架构与原理、签名阶梯、约束（开发者） |
| Plans/implementation-plan.md | 设计决策与实测结论记录（动 VirtualDisplay 层前必读） |
| Plans/multi-display-spike.md | 多屏与多实例实测结论（动 Sunshine 集成层前必读） |
| AGENTS.md | AI 编码代理的项目规则 |
