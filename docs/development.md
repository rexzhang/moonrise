# 开发

## 常用命令

```bash
swift build                   # 构建
swift test                    # 单测（124 项：身份向量、conf 编辑与按键移除、规格校验、边界判定、配置迁移与端口分配、收敛计划、预设、实例键集/端口族/副本、配对状态防覆盖、默认屏幕选择重置、非受管进程分类与结束、串流标记状态机、ConfigStore 存取与迁移、版本比较与最低支持判定）
bash scripts/install-app.sh   # 签名并安装为 /Applications/MoonRise.app
bash scripts/package-app.sh /tmp/stage [--universal]   # 只组装 App 到暂存目录（不签名、不安装）
bash scripts/make-cert.sh          # 一次性：生成自签代码签名证书 MoonRiseSelfSign
bash scripts/make-cert.sh --trust  # 一次性：应用用户域信任（弹框点"始终信任"）
```

### App 图标更新

改 logo 后运行：

```bash
.venv/bin/python scripts/logo_process.py <新logo源图.png>   # 抠图裁剪合成，重出 masters + iconset
bash scripts/install-app.sh
```

可选 macOS 26+ 新格式（IconComposer 导出的 .icon，系统直出、无系统托盘白圈）：

1. IconComposer 打开 `assets/brand/logo/moonrise-fg-1044x865.png`（透明双屏前景图层）
2. 背景设纯色 `#101318`，导出为 `assets/brand/MoonRise.icon`
3. 重新运行 `bash scripts/install-app.sh`（脚本检测到 .icon 会自动装入 bundle）

## 模块结构

- Sources/VirtualDisplayObjC：CGVirtualDisplay 私有 API 薄封装（CGVirtualDisplayPrivate.m 手动引用计数 -fno-objc-arc；运行时类/selector 全量校验，缺失时点名报错，不崩溃）
- Sources/MoonRiseCore：核心库
  - VirtualDisplay/：规格与校验（DisplaySpec）、预设库（DisplayPresets）、多槽控制器（Controller）、收敛计划（DisplayReconcilePlan）、活动显示器列表（DisplayList）、捕获权限检测（CapturePermission）
  - Sunshine/：ConfFile（行级编辑与按键移除）、InstanceConf（实例文件布局、conf 键集与端口族分配）、SunshineSync（逐槽实例 conf 同步）、ChildProcessSunshineManager（子进程托管：独立 HOME/端口预检/退避重启）、SunshineInstanceRegistry（实例登记）、ManagedSunshineStore（受管下载与验签）、InstanceWebAPI（实例 Web UI API 通道：loopback + 证书 pin）、DefaultSunshineReset（重置用户默认 Sunshine 屏幕选择）、StreamStateMonitor（日志尾随判定串流状态）
  - Config/：AppConfig（配置模型与迁移）+ ConfigStore（@Observable，UserDefaults 单键存储）
  - State/：StateFile（运行态落盘，只写不读）
  - Display/：HostDisplayModeKeeper（host 缩放基线保持）
  - Support/：Fnv1a、Log、Paths
- Sources/MoonRiseBar：菜单栏 App（MoonRiseApp @main 场景定义、AppController 相位与编排、DisplayOrchestrator 建屏与收敛执行、SettingsWindow 设置六页 + 修改/添加视图、PairingWindow、ScreenEditWindow、DiagnosticsWindow 诊断检查模型、BrandGlyph、ListContentSizeKey）
- Tests/MoonRiseCoreTests：核心库单测
- assets/：Info.plist（版本号与构建号单一来源）、brand/（图标源与 iconset）
- scripts/：make-cert.sh（自签身份）、package-app.sh（App 组装，本机与 CI 共用）、install-app.sh（本机签名安装）、logo_process.py（图标生成）
- .github/workflows/release.yml：v* tag 触发的构建、自签名与 GitHub Release 发布
- AGENTS.md：AI 编码代理的项目规则（硬约束清单，改动 VirtualDisplay 层前必读）
- Plans/implementation-plan.md：设计决策与实测结论记录；Plans/multi-display-spike.md：多屏与多实例实测报告

## 架构与原理

MoonRise 在 host（本机 Mac）上用 CoreGraphics 私有 API 创建 HiDPI 虚拟屏幕（多扩展屏：Moon 1…Moon N），每屏绑定一个 Sunshine 实例串流；远程 Moonlight 端全屏显示，Retina 面板 1:1 像素映射。

### 总体架构

```mermaid
flowchart LR
    subgraph host["host（Mac）"]
        app["MoonRise.app<br/>（菜单栏：状态 + 每屏开关；设置窗口：通用/屏幕管理/Sunshine/权限/诊断/关于）"]
        s1["虚拟屏 Moon 1<br/>2560×1600 HiDPI@60"]
        s2["虚拟屏 Moon N<br/>（逐屏规格）"]
        inst["受管 Sunshine 实例 ×N<br/>（独立 conf/二进制副本/凭据/端口/HOME）"]
        user["用户默认 Sunshine<br/>（独立运行，端口族 47989）"]
        app -->|"CGVirtualDisplay 按槽位建屏/销毁"| s1
        app --> s2
        app -->|"实例 conf：output_name / port / 凭据 / file_apps"| inst
        s1 -->|"捕获 → 独立实例编码"| inst
        s2 --> inst
        app -.->|"不托管：不启动/不读写<br/>（确认后可重置默认屏幕，或在 Sunshine 页逐进程结束非受管进程）"| user
    end
    inst -->|"H.264 · 端口族 48089 起步进 100"| c1["Moonlight 客户端 A…"]
    user -.->|"用户自管"| c2["Moonlight 客户端（可选）"]
```

- 每块屏（含 Moon 1）都绑定 MoonRise 自有受管实例（~/.config/moonrise/sunshine-instances/<uuid>/：conf + bin/ 整 bundle 可执行副本 + credentials/ 独立 CA + home/ 子进程 HOME + 日志）；配置里的无端口槽只在 ConfigStore 串行入口补分配（48089 起步进 100，整端口族 bind 探测），分配后冻结。用户默认 Sunshine（~/.config/sunshine/）不参与 MoonRise 任何流程；设置页提供经确认的「重置 Sunshine 的默认屏幕」（仅删默认 conf 的 output_name）。
- 二进制副本独立路径是 macOS 27 的硬要求：同一路径的并发捕获被系统串行化（第二进程永久挂起，spike S7 实测）。
- 副本形态（spike S8）：受管源与实例副本均为官方 .app 整 bundle 拷贝（bin/<源 bundle 名>/）——官方二进制带启动约束，裸拷贝在 bundle 外 exec 即被 SIGKILL。新鲜度以可执行文件 SHA-256 对锚，源升级后刷新。
- 变更经 diff 收敛（DisplayReconcilePlan）：只重建改动屏，保留屏的串流不中断；实例启动/重启串行执行。

### 设计要点

- 生命周期即进程：App 启动按上次开关状态逐屏建屏，退出销毁全部并连带停止全部实例。
- 逐屏规格：名称（自动 Moon N 跳过已用名，可改唯一名）、宽高、刷新率、HiDPI 逐屏配置；名称与端口创建时冻结（改名 = 身份变化 = 记忆重置 + 重建）；删屏编号留洞。
- HiDPI 实现原理：声明主模式（W×H）+ 逻辑模式（W/2×H/2），macOS HiDPI 倍化合成生成全倍 Retina 模式；HiDPI 关闭时只有主模式。
- 身份稳定：vendor/product/serial 由（名称+像素尺寸）FNV-1a 推导（vendor 0x6D6F "mo"、product 0x6F6E "on"，连读 moon），跨重启不变；多屏身份唯一性靠显示名唯一保证。
- 逐屏开关：enabled 持久化，停用 = 停实例+销屏、槽位冻结属性保留；收敛只对已启用屏 diff，停用屏不被守护复活。
- 实例对外名称：实例 conf 的 sunshine_name = 屏幕显示名，客户端连接后主机名即屏名。
- 音频不处理：全局「禁用音频串流」写全部实例 conf；host 本地照常出声。
- Sunshine 来源与托管：来源唯一 = 受管目录（~/.config/moonrise/sunshine/Sunshine.app，ManagedSunshineStore 手动获取——官方 GitHub release、本机架构资产、验签 LizardByte TeamID F8XQ7XCN2R、原子换装；支持的最低版本 v2026.1112，其 ScreenCaptureKit 捕获修复了 macOS 27 的 AVFoundation 错绑与停滞，spike S8）。未获取 = 锁定态：不建屏/不启实例/不同步 conf，菜单与屏幕管理页引导设置窗口 Sunshine 页。全部实例均为子进程独占托管（退出连带停止，异常退避重启；子进程设逐槽 HOME 隔离 Sunshine 隐式写入）；托盘抑制走 conf 键 system_tray = disabled（上游原生，全实例生效）。
- 设置存储：ConfigStore（@Observable，UserDefaults 单键 "appConfig" JSON blob）为全部设置的单一来源；所有修改经 store.mutate 收口（改 → 持久化 → 通知）；旧 config.json 首启自动导入并归档 .imported。state.json 是运行态事实不是设置，不经 ConfigStore。
- 不触碰外部进程（单一例外）：MoonRise 只 stop 自己 spawn 的子进程；用户独立 Sunshine（哪怕 fork 出子进程）不主动扫描、不清杀、不接管。唯一例外 = Sunshine 页「非 MoonRise 管理的 Sunshine 进程」中用户逐进程确认的「结束」（SunshineProcessSweeper：先 SIGTERM、未退再 SIGKILL，强制前复核可执行路径；受管实例与自身进程不列出）。端口族被占时报错留槽，释放后点「重启串流」重试。
- 串流状态：逐实例日志尾随（log_path 分流）识别会话开始/结束，菜单栏每屏一行显示开关图标与状态词（串流中 / 空闲 / 未启用 / 离线）；看门狗 30s 对账兜底。
- 客户端发现：Moonlight 按 IP 去重，自动发现只认其一——全部屏以手动添加 IP:端口 为主路径（本机 IP 集中显示在设置屏幕管理页顶部，端口见屏幕卡片徽章）；逐实例 PIN 配对（共享 CA 不免配对，spike S2 实测）。

### 品牌配色

- 强调色 = 月光银蓝 `#7680B2`，定义于 `Sources/MoonRiseBar/GlassSurface.swift`（`Color.moonriseAccent`），经四个场景根的 `.tint(Color.moonriseAccent)` 流动全窗：行图标、端口/等效徽章、Sunshine 信息区实例名、诊断组头、玻璃强调按钮（glassProminent）与全部系统控件。
- 选择理由：月光的真实观感是冷调银蓝（反射阳光，夜间暗适应下视觉偏冷），取月光银辉的色相 0.64、低饱和；有意避开 README 头图渐变的紫罗兰色相 0.748——那是图片底色族，不是月光本身。
- 单色双模：不随外观切换。浅色底对比 3.8:1、深色底对比 4.4:1（WCAG 对比口径，UI 强调元素 ≥3:1 达标）；纯月光白（亮度 ~0.85+）在浅色底不足 1.5:1，故不可作单档强调色。
- 调整方式：只改 `GlassSurface.swift` 的 `moonriseAccent` 一处；候选评估口径 = HLS（色相/亮度/饱和）+ WCAG 对比（浅色基准 `#FFFFFF`、深色基准 `#1C1C22`）。

### 配对与凭据持久化

每个 Sunshine 实例独立配对、独立凭据。端口族以实例冻结端口 base 为基准（48089 起步进 100 取首个整族空闲；默认族 47989 留给用户独立 Sunshine）：

- base：nvhttp 明文 HTTP——Moonlight 配对舞步（/pair）走这里
- base−5：nvhttp HTTPS——配对后的所有客户端请求在此做 TLS 客户端证书校验
- base+1：Web UI（confighttp）——MoonRise 配对窗口的 API 通道
- base+21：RTSP——串流会话

配对时序（PIN 窗口路径）：

```mermaid
sequenceDiagram
    participant c as Moonlight 客户端
    participant s as Sunshine 实例（nvhttp）
    participant w as confighttp（Web UI）
    participant m as MoonRise 配对窗口

    c->>s: GET /pair?phrase=getservercert（base 明文）
    Note over s: 建会话（uniqueid 为键），响应扣住等 PIN
    m->>w: GET /api/pin 轮询（2s）
    w-->>m: 待配对设备列表
    m->>w: POST /api/pin（pairing_id + PIN + name）
    w->>s: PIN 派生密钥，放行扣住的 getservercert 响应
    c->>s: clientchallenge → serverchallengeresp → clientpairingsecret
    Note over s: 哈希/签名校验 → add_authorized_client（内存 + file_state 落盘）
    w-->>m: {"status": 最终结果}（阻塞到舞步结束，最长 30s）
    c->>s: 后续请求走 base−5 HTTPS，逐握手校验客户端证书
```

机制要点：

- POST /api/pin 是阻塞语义：返回的 status 即最终配对结果；配对成功与失败都会移除会话——"会话消失"不能作为成功判据，权威判定 = 响应 status 或 GET /api/clients/list。
- GET /api/pin 只列 phase=NONE 的会话；会话 5 分钟过期；/unpair 端点已从 nvhttp 移除（客户端发 /unpair 落 404，无副作用）。
- 同一证书在 named_devices 存多条时，Sunshine 判歧义直接拒绝（出示正确证书也过不了）——配对状态正常落盘后不会积累。
- 实例 conf 的 file_state（配对状态）与 credentials_file（Web UI 凭据存储）都指向实例 credentials/state.json；缺 file_state 会落到全局默认路径（~/.config/sunshine/sunshine_state.json），跨实例互相污染，也会写进用户独立 Sunshine 的状态文件。credentials_file 缺省取 file_state 值。
- state.json 双用途：顶层 username/salt/password 是 Web UI 凭据哈希（confighttp 启动读取），root 是配对状态（nvhttp 写回时保留顶层字段）。清掉顶层字段 = Web 凭据归零、全部 /api 请求 302 回 /welcome。
- Web 凭据预置：实例创建后凭据为空，MoonRise 调 POST /api/password 写入随机凭据并存 credentials/webui.json（0600）；配对窗口开窗时从磁盘加载，重置凭据后需重开窗口。
- 通道安全：MoonRise 的实例 Web API 只连 loopback 的 https://localhost:<base+1>，以槽内受管证书 pin 服务端叶证书——端口被其他进程占用时凭据不发、写操作不执行；不跟随重定向。
- 客户端证书不一致：客户端在配对舞步里上交的证书必须与它后续 TLS 握手出示的证书一致，否则服务端拒绝（"Client certificate identity is not enabled"）。旧版 moonlight-iOS 存在两者不一致的缺陷——重装客户端可解（钥匙串身份随重装重新生成）。

### 权限机制（macOS 27 实测）

MoonRise 需要两项权限，授权对象都是 MoonRise 自身（com.rexzhang.moonrise）：

- 屏幕捕获（kTCCServiceScreenCapture）：Sunshine 以子进程运行，macOS 按责任进程（responsible process）向 MoonRise 收权限——给 sunshine 二进制单独授权无效。
- 输入控制（辅助功能，AXIsProcessTrusted）：Moon 端键鼠控制需要。

机制要点：

- TCC 条目注册必须由 MoonRise 本进程调用官方 API（CGRequestScreenCaptureAccess / AXIsProcessTrustedWithOptions）完成：子进程触发的检查只弹窗、不写系统设置条目。
- 授权持久化依赖稳定签名：ad-hoc 签名每次重建 cdhash 变化，tccd 拒绝持久化授权 → 必须用 MoonRiseSelfSign 自签证书（或 Developer ID）签名。
- 实测参考：Duet（com.kairos.duetMac）走 kTCCServiceRemoteDesktop（无 ScreenCapture 条目）也可捕获；MoonRise 授权后若仍有问题可研究该路径。

### 私有 API 调用序列

虚拟屏使用 CoreGraphics 私有 ObjC 类（CGVirtualDisplayDescriptor / CGVirtualDisplay / CGVirtualDisplaySettings / CGVirtualDisplayMode，dyld 共享缓存内，无需 kext 与 TCC 权限）：Descriptor 逐 setter 构建（名称/最大像素/物理尺寸/身份/queue，不装 terminationHandler），Display 以 Descriptor 初始化后经 Settings 应用模式数组与 HiDPI 标记，销毁 = release 恰好一次后轮询活动列表消失（~0.3s）。发消息前必须 objc_getClass + class_getInstanceMethod 全量校验，缺失时点名报错、不崩溃。

完整调用链与实测结论见 Plans/implementation-plan.md。

## 签名阶梯

install-app.sh 自动按优先级选择签名身份：Developer ID（付费开发者账号，最耐久且可分发）> MoonRiseSelfSign 自签（本机与发行共用，免费）> ad-hoc（仅临时，TCC 授权不持久）。

- 生成 MoonRiseSelfSign：bash scripts/make-cert.sh 后 bash scripts/make-cert.sh --trust（一次性机器配置）
- 证书/私钥在登录钥匙串，证书副本在 ~/.config/moonrise/certs/
- 同一身份同时用于本机安装与 GitHub Actions 发布：源码安装与下载版之间切换不改变 TCC 授权锚点
- 切换到 Developer ID 后：TCC 授权锚点变化，需要重新授权一次；此后随 TeamID 稳定

## 发布流水线（GitHub Actions）

`on.push.tags: ['v*']` 触发 `.github/workflows/release.yml`：在 `macos-26` 上跑单测、组装 Universal App、以固定自签名签署，再把 ZIP 与 `.sha256` 发布到该 tag 的 GitHub Release。发布前对解包产物断言签名身份、Bundle ID、版本与双架构，校验 SHA-256 并核对草稿资产后才转正。分支 push 与 PR 不发版；tag 删除事件跳过。

版本与构建号单一来源 = `assets/Info.plist`（本机安装与 CI 共用 `scripts/package-app.sh`）。tag 必须指向 `main` 历史中的提交，且等于 `v` + `CFBundleShortVersionString`（当前约定 `vX.Y.Z`），否则工作流失败且不发布。`LSMinimumSystemVersion` 与 `Package.swift` 的 macOS 14 一致。

签名要点：

- 本机安装与发行版共用 `MoonRiseSelfSign` 自签身份（`scripts/make-cert.sh` 生成）：同一证书跨重建、跨源码安装与下载版保持签名身份，TCC 授权连续。
- CI 只在签名步骤导入凭据：GitHub `release` Environment 的 secrets `MACOS_SIGNING_P12_BASE64`、`MACOS_SIGNING_P12_PASSPHRASE`，变量 `MACOS_SIGNING_CERT_SHA256`。私钥、P12、口令不进仓库与日志。
- 该私钥同时存在于本机登录钥匙串与 GitHub secrets：本机或 CI 任一侧泄露即等于签名身份泄露；轮换必须两侧同步更换，并会触发一次 TCC 重新授权。
- 身份按固定 SHA-256 指纹校验后以证书 SHA-1 精确选择；缺 secret、指纹不符、签名失败一律失败，不回退 ad-hoc。
- 自签证书在临时钥匙串中默认不受信任，`find-identity -v` 不列出；流水线用不带 `-v` 的匹配列表取身份，并用 `codesign --keychain` 限定钥匙串，不改系统信任设置与钥匙串搜索列表。
- 发布 job 与签名隔离，只持有 `contents: write`；`gh release create --verify-tag --draft` 上传资产后再转正，已存在 Release 时失败而不覆盖。

一次性配置（维护者）：

```bash
# 1. 本机生成并信任自签身份（CN 固定 MoonRiseSelfSign；10 年有效）
bash scripts/make-cert.sh
bash scripts/make-cert.sh --trust

# 2. 导出身份为加密 PKCS#12（钥匙串访问：我的证书 → MoonRiseSelfSign → 导出；
#    或 CLI security export 交互输入导出密码），保留离线加密备份
security export -t identities -f pkcs12 -k ~/Library/Keychains/login.keychain-db -o MoonRiseSelfSign.p12
base64 -i MoonRiseSelfSign.p12 | pbcopy   # 存入 secret MACOS_SIGNING_P12_BASE64

# 3. 证书指纹（与导出时的私钥一致）
security find-certificate -c MoonRiseSelfSign -p | openssl x509 -noout -fingerprint -sha256
# 输出存入变量 MACOS_SIGNING_CERT_SHA256（去冒号，大小写不敏感）
```

随后在仓库 Settings → Environments 创建 `release`：添加上述 secrets/variables（P12 的导出密码即 `MACOS_SIGNING_P12_PASSPHRASE`），部署规则只允许 `v*` tag；再用 tag 规则限制谁能创建或更新 `v*`。P12 加密备份离线保存。

故障处理：

- 构建、签名或往返校验失败不产生发布，按日志修复后 `gh run rerun <run-id>`。签名失败常见原因：缺 secrets、P12 口令错误、`MACOS_SIGNING_CERT_SHA256` 与证书不符。
- 发布 job 在资产上传后、转正前中断会留下草稿：核对资产后 `gh release edit <tag> --draft=false` 发布；要重跑则先 `gh release delete <tag> --yes` 删除草稿（工作流遇已存在 Release 会失败且不覆盖）。
- tag 与版本不一致时工作流在第一步失败：修正 `assets/Info.plist` 版本并重新走 bump 流程后再推新 tag，不移动已推送的 tag。

边界：自签不是 Developer ID，也没有 Apple 公证；下载包在默认 Gatekeeper 下可能被拦截，需右键「打开」或去隔离属性，文档不要求关闭系统安全功能。与源码安装共用同一身份，因此两侧切换不需要重新授权；改用 Developer ID 或更换证书时才会改变 TCC 授权锚点。

## 约束与注意

- 私有 API 调用纪律、MRC、销毁语义、身份恒定、conf 键集等硬约束见 AGENTS.md——违反会造成静默功能损坏。
- 依赖 CoreGraphics 私有 API（macOS 更新可能失效；App 以菜单错误状态点名缺失项，不会崩溃）。
- 虚拟屏位置不做程序控制（避免“改排列后无法销毁”陷阱），首次手动拖放后由 macOS 记忆。
- 分辨率变更 = 销毁重建（约 1–2s），期间该屏上的窗口会暂时回到主屏。
