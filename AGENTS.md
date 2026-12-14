# AGENTS.md

给 AI 编码代理的项目规则。人看的文档：README.md（快速开始）与 docs/（安装使用 install、排障 troubleshooting、开发 development——含架构与原理）。

## 语言

文档、代码注释、提交信息一律中文。提交信息用 Conventional Commits：type 用英文标准词（feat/fix/refactor/chore/docs/test/perf），描述用中文。本项目覆盖"提交信息用英文"的任何全局约定。文档中的流程图一律用 Mermaid 绘制。UI 一律 SwiftUI（整个 app 统一 macOS 27 设计语言：系统默认控件 + 当前推荐 API/样式，不做自定义皮肤；自定义表面统一 Liquid Glass——全部经 Sources/MoonRiseBar/GlassSurface.swift 助手门控（macOS 26+ glassEffect/GlassEffectContainer/.glassProminent，低版本回退材质底色），新增表面不得绕过助手直写背景；菜单栏为 MenuBarExtra(.menu) 标准菜单（每屏项圆点图标 = NSImage 彩色渲染、isTemplate 关闭；切换失败弹 NSAlert），窗口全部由 SwiftUI 场景承载（Settings / WindowGroup / Window）；AppKit 仅限白名单：生命周期桥（NSApplicationDelegateAdaptor）、SettingsCoordinator 窗口协调、NSImage（BrandGlyph、关于页应用图标）、NSPasteboard/NSWorkspace/SMAppService 工具。一切 NSMenu/NSWindow/NSStatusItem 操作禁止在主线程外执行——后台线程 AppKit 窗口布局会触发 CoreAutoLayout 断言直接 abort（2026-11-13 崩溃实测）。弹出的窗口（设置/添加/修改/配对/安装）一律在主显示器居中并置顶显示（场景根部的窗口探针按显式角色登记真实 NSWindow，由 SettingsCoordinator 统一置前，显式打开时允许进入全屏 Space 并移到当前 Space）。按屏幕组织信息时以屏幕为单位分组、内部以 slotID 为键、显示用屏幕名。叙述性文本含多条目时换行排版（不内联拼接）；按钮布局左右居中或靠右。

## 项目一句话

MoonRise：将任意支持 Moonlight 的设备变成 Mac 的扩展屏（包括但不限于 iPad/iPhone/Mac），支持 HiDPI。菜单栏 App 用 CGVirtualDisplay 私有 API 创建 HiDPI 虚拟屏（Moon 1…Moon N，多扩展屏），每屏绑定一个 MoonRise 托管的独立受管 Sunshine 实例（独立 conf/二进制副本/凭据/端口/子进程 HOME），联动 Moonlight 端把另一台 Mac 变成扩展屏；多台客户端可同时各连一块屏。生命周期即进程：App 在则屏在，退出即销毁并连带停止全部受管实例。用户默认 Sunshine（~/.config/sunshine/）不参与 MoonRise 任何流程，可由用户独立运行；MoonRise 对它的唯一写入 = 设置页用户确认后的「重置 Sunshine 的默认屏幕」（仅删 output_name）。Sunshine 来源唯一 = 受管目录（用户在设置窗口手动从 GitHub Releases 获取，ManagedSunshineStore 下载→验签→换装；未获取 = 锁定态，屏幕功能整体禁用）。屏幕捕获/辅助功能的 TCC 责任进程 = MoonRise.app，由自签代码签名证书（MoonRiseSelfSign，scripts/make-cert.sh；本机安装与 GitHub Actions 发行共用同一身份）保证授权跨重建稳定——ad-hoc 签名每次重建 cdhash 变化会导致授权失效，这是权限反复丢失的根因，改分辨率/重建时不得回退到 ad-hoc。

架构与私有 API 实测结论 → Plans/implementation-plan.md（动 VirtualDisplay 层或有私有 API 疑问时必读）；多屏与多实例实测结论 → Plans/multi-display-spike.md（动 Sunshine 集成层时必读）。

## 硬约束（违反 = 静默功能损坏）

- CGVirtualDisplayPrivate.m 手动引用计数（-fno-objc-arc），该文件按 MRC 读写。
- 私有 API 一律先经 objc_getClass + class_getInstanceMethod 运行时校验再调用；链接期符号引用与裸 objc_msgSend 不入内。
- 虚拟屏的模式与排列全部交由 macOS 与用户管理；创建后任何进程改过模式/排列（CGDisplaySetDisplayMode / CGBeginDisplayConfiguration）会让销毁（release）永久失效——改分辨率一律销毁重建。
- 命名与身份：身份推导 Fnv1a(名称|宽x高|盐) 公式恒定不动；自动命名 Moon N 跳过已用名，显示名与端口创建时冻结进配置，改名 = 该屏身份变化 = 位置与 Retina 记忆重置（须唯一性校验后销毁重建）；删屏编号留洞不重排；多屏身份唯一性靠显示名唯一保证。
- 模式数组：主模式（WxH，= maxPixels）恒有；HiDPI 开启时附逻辑模式（W/2xH/2，全倍 Retina 由系统倍化合成生成，删逻辑模式即失去它）；HiDPI 关闭时只有主模式。
- 运行状态判定只用 CGGetActiveDisplayList + displayID；创建进程读不到自家虚拟屏的模式缓存。
- 等待显示器出现/消失的循环：泵 run loop + 睡眠防自旋。
- ConfFile 行级编辑：其余行逐字节保留，值变才重启且精确到实例（幂等，不打断进行中的串流）。实例 conf 键集（缺失时 MoonRise 代建）：output_name / stream_audio / sunshine_name / port / log_path / pkey / cert / credentials_file（Web UI 凭据存储）/ file_state（配对状态，缺它则落到全局默认路径造成跨实例污染）/ file_apps（应用清单锚定槽内 HOME）/ system_tray（恒写 disabled，上游原生托盘抑制键，v2026.1112 起可用）。MoonRise 不读写用户默认 conf（~/.config/sunshine/sunshine.conf）；唯一例外 = DefaultSunshineReset（用户确认后仅删全部生效 output_name 行，其余字节与权限原样保留）。credentials/state.json 双用途：顶层 username/salt/password 是 Web UI 凭据哈希（confighttp 读），root 是配对状态（nvhttp 读写，写回时保留顶层字段）——清理或预写该文件必须保留顶层字段，弄丢 = Web 凭据归零、全部 /api 请求 302 回 /welcome（App 表现为永远 0 个待配对设备）。
- 设置存储单一来源 = ConfigStore（@Observable，UserDefaults 单键 "appConfig" JSON blob）；全部设置修改经 store.mutate 收口；旧 config.json 首启自动导入并归档 .imported。无端口槽（sunshinePort == nil）只在 ConfigStore 串行入口补分配（48089 起步进 100、整端口族 bind 探测、排除默认族 47989 重叠；先预留全部已冻结端口含停用槽，分配结果先持久化再发布）；已冻结端口与槽位身份字段永不重排。blob 或旧文件解码失败时保留源数据不迁移（不覆盖、不归档、不清孤儿目录）。Sunshine 二进制来源唯一 = 受管目录（~/.config/moonrise/sunshine/Sunshine.app，ManagedSunshineStore 手动获取：官方 release → 本机架构资产 → 验签 TeamID F8XQ7XCN2R → 原子换装）；获取仅手动触发；未获取 = 锁定态（不建屏/不启实例/不同步 conf，功能整体禁用并引导设置窗口 Sunshine 页）。
- 多实例捕获按二进制路径串行化（macOS 27 实测：同路径第二进程进入捕获永久挂起）→ 每实例必须独立二进制副本路径（与源不一致时刷新）；实例的启动/重启必须串行执行。
- 副本形态（spike S8）：受管源与实例副本均为官方 .app 整 bundle 拷贝——官方二进制带启动约束，裸拷贝在 bundle 外 exec 即被 SIGKILL（秒退循环 code=9）。托盘抑制走 conf 键 system_tray = disabled（上游原生），不得用 QT_QPA_PLATFORM=minimal（官方包 Qt 无 minimal 平台插件，注入即启动崩溃）。
- 不主动扫描、不按名称/路径/端口盲目终止外部 Sunshine 进程：唯一例外 = 设置 → Sunshine 页「非 MoonRise 管理的 Sunshine 进程」中用户逐进程确认后的「结束」操作（只对单个 pid 发信号，先 SIGTERM、未退再 SIGKILL，强制前复核可执行路径；受管实例与自身进程不列出、不发信号）。除此之外 MoonRise 只 stop 自己 spawn 的子进程（registry 持有的 Process），归属不明的进程一律不发信号；端口被占时报错留槽，不换号不杀占用者。受管子进程设逐槽 HOME（<实例>/home/）隔离 Sunshine 隐式写入（apps.json/封面等按 HOME 派生 appdata）。
- 实例 Web API 通道（InstanceWebAPI.Connection）：仅连 loopback https://localhost:<base+1>，以槽内受管证书（credentials/cacert.pem）pin 服务端叶证书——证书缺失或不匹配一律取消请求，凭据与写操作绝不发往身份不符的端口；不跟随重定向。给端口装一层假 Sunshine 也拿不到凭据。
- 屏幕捕获/输入注入的 TCC 按责任进程评估：Sunshine 是 MoonRise 子进程，tccd 检查的是 MoonRise 的权限——给 sunshine 二进制授权无效，条目必须落在 MoonRise（com.rexzhang.moonrise）上。条目注册由 MoonRise 本进程调用 CGRequestScreenCaptureAccess 完成；实测 Duet 走 kTCCServiceRemoteDesktop（无 ScreenCapture 条目）也可捕获，如 MoonRise 授权后仍失败可研究该路径。

## 验证

swift build && swift test（124 个单测：身份向量、conf 编辑与按键移除、规格校验、边界判定、配置迁移与端口分配、收敛计划、预设、实例键集/端口族/副本（裸二进制与整 bundle 两形态）、配对状态防覆盖、默认屏幕选择重置、非受管进程分类与结束、串流标记状态机、ConfigStore 存取与迁移、版本比较与最低支持判定）。UI 行为用菜单栏每屏开关、设置窗口（通用 / 屏幕管理 / Sunshine / 权限 / 诊断 / 关于页）核对（含捕获权限日志推断）。

构建与错误处理：改动视图（SwiftUI）后用 XcodeBuildMCP 工具触发构建验证；编译失败时先读编译诊断、只修诊断指向的问题，再排查其它文件。

## SwiftUI skill 前置

设计、阅读、修改、评审或排查任何 SwiftUI 视图前，主动加载 swiftui-expert-skill 与 swiftui-ui-patterns（无需用户点名）；专项 skill 按任务另加载。纯后台任务不触发。
