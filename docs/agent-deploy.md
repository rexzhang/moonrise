# AI agent 辅导部署手册

本文件供 AI agent 阅读：最终用户把 MoonRise 仓库网址粘贴给 agent，agent 按本手册辅导用户完成部署到本机，并逐阶段验证。

## 使用说明（给 agent）

- 可自动化的命令：直接执行，并与每步"预期输出"核对——不一致即停下，按〈故障映射〉定位，不要跳过失败继续
- 系统 UI 步骤（获取 / 授权 / Retina / 配对）：agent 无法代替操作——按各阶段"用户指引"给出逐级点击路径，等用户完成后跑锚点确认
- 不确定状态时先跑〈验证锚点汇总〉再行动
- 手册描述与实际不符时以实际为准，并向用户说明差异（手册可能滞后于脚本）

## 前提核查（部署前逐条执行）

| 核查项 | 命令 | 达标 |
|---|---|---|
| macOS 版本 ≥ 14 | `sw_vers -productVersion` | 14.0+（实测 27） |
| Xcode 命令行工具 | `swiftc --version` | 输出版本号（无则 `xcode-select --install`） |
| 芯片架构 | `uname -m` | `arm64` 或 `x86_64` |
| 签名身份 | `security find-identity -v -p codesigning` | 出现 MoonRiseSelfSign 或 Developer ID（无 → 第 1 阶段补做） |

## 部署流程

### 阶段 1：签名证书（一次性）

命令：`bash scripts/make-cert.sh` 生成证书，随后 `bash scripts/make-cert.sh --trust` 应用用户域信任。

用户指引：--trust 步骤系统弹框点"始终信任"。

锚点：`security find-identity -v -p codesigning` 出现 "MoonRiseSelfSign"。

注意：此证书保证 TCC 授权跨重建稳定——缺失时禁止进入阶段 2。

### 阶段 2：克隆与构建安装

命令：

    git clone https://github.com/rexzhang/moonrise.git
    cd moonrise
    bash scripts/install-app.sh

预期输出：`Build complete` → `✅ 已用签名身份：MoonRiseSelfSign（TCC 授权跨重建稳定）` → `✅ 安装完成：/Applications/MoonRise.app`。

锚点：`codesign -dvv /Applications/MoonRise.app` 的 Authority 非 "-"（即非 ad-hoc）。

红线：脚本打印 ad-hoc 警告时停下，先完成阶段 1——ad-hoc 会导致每次重建后 TCC 授权失效。

### 阶段 3：启动

命令：`open /Applications/MoonRise.app`

锚点：`pgrep -x MoonRise` 有输出；菜单栏出现 Moon 图标。

说明：App 以菜单栏形态运行（无 Dock 图标）；首次启动会自动打开设置窗口进入引导。

### 阶段 4：受管 Sunshine 获取（用户 UI）

用户指引（逐级）：

1. 点菜单栏 Moon 图标 → 「设置…」
2. 自动打开"Sunshine"页 → 点「检查」
3. 等主按钮可用后点击 → 安装窗口内点「安装」
4. 等待进度四阶段（查询版本 → 下载 → 提取 → 验签 → 换装）完成，状态组变"就绪"

失败处理：网络失败直接重试；GitHub 限流按提示时间重试；详见 docs/install.md〈首次设置 · 第 1 步〉。

锚点：无命令锚点（UI 状态）——状态组"就绪"即通过。未就绪时屏幕功能整体锁定属设计行为（App 会自动打开该页）。

### 阶段 5：权限授予（用户 UI）

用户指引：

1. 设置 → 权限页 → 点「请求屏幕捕获授权」→ 系统弹窗点"允许"
2. 点「请求输入控制授权」→ 系统设置打开 MoonRise 开关

锚点：权限页两行变"已授予"，数秒内自动变绿。

注意：授权对象是 MoonRise 本身——给 sunshine 二进制授权无效；授权翻转后 Sunshine 会自动重启重跑编码器探测。

### 阶段 6：Moon 端连接（用户 UI）

用户指引：

1. Moon 端安装 Moonlight macOS Enhanced（macOS 推荐客户端）
2. MoonRise 屏幕管理页：记下卡片端口徽章与页面顶部的本机 IP
3. Moonlight 手动添加 `IP:端口`（自动发现按 IP 去重不可靠，手动为准）
4. Moonlight 发起连接 → 客户端显示 4 位 PIN → MoonRise 该屏「配对…」窗口提交 PIN
5. 视频参数：分辨率 = 屏幕像素尺寸、60fps、H.264、全屏、音量 0
6. Retina：系统设置 → 显示器选中 Moon 屏，分辨率选逻辑分辨率（"看起来像"的一半），排列拖到主屏旁

点击级细节见 docs/install.md〈Moon 端〉〈配对〉〈多扩展屏〉。

锚点：`~/.local/state/moonrise/state.json` 对应屏 `syncStatus=已同步`；MoonRise 诊断页逐屏全绿。

## 验证锚点汇总

| 锚点 | 命令 / 路径 | 通过标准 |
|---|---|---|
| 进程 | `pgrep -x MoonRise` | 有输出 |
| 签名 | `codesign -dvv /Applications/MoonRise.app` | Authority=MoonRiseSelfSign 或 Developer ID |
| 端口监听 | `lsof -nP -iTCP:<端口> -sTCP:LISTEN` | sunshine 进程监听（端口以卡片徽章为准，新装首屏通常 48089） |
| 逐槽状态 | `~/.local/state/moonrise/state.json` 的 `screens[].syncStatus` | 已启用屏 = 已同步 |
| 实例目录 | `~/.config/moonrise/sunshine-instances/` | 每个已启用屏一个 UUID 目录 |
| 实时日志 | `log stream --predicate 'subsystem == "com.moonrise"'` | info 级不落盘，`log show` 查不到，须实时流 |

## 故障映射（症状 → 处理）

- 客户端连接瞬断：主机证书重建后旧条目失效——Moonlight 删除旧主机条目重新添加并 PIN 配对（docs/troubleshooting.md〈配对类〉）
- 权限反复丢失：安装用了 ad-hoc 签名——回阶段 1 重做证书并重装（〈权限类〉）
- 端口被占用：MoonRise 不杀占用进程；释放端口后对该屏点「重启串流」（〈多屏类〉）
- 串流黑帧 / 串屏：受管 Sunshine 版本低于 v2026.1112——Sunshine 页「检查」后「更新」（〈进程类〉）
- 更多症状：docs/troubleshooting.md 全表按节索引

## 护栏（agent 禁令）

- 禁止运行 `.build` 目录的裸调试二进制——会以独立配置域启动并删除真实实例目录（确需运行调试构建须隔离数据路径）
- 禁止在 Sunshine 页之外扫描、清杀、接管 sunshine 进程；设置页的「结束」只能由用户逐进程确认后触发（先 SIGTERM 再按需 SIGKILL），受管实例与自身进程不在可结束范围
- 禁止修改 `~/.config/moonrise` 与 `~/.config/sunshine` 的数据内容（卸载清理仅按 docs/install.md〈卸载与清理〉执行）
- 禁止在签名身份缺失时以 ad-hoc 完成安装

## 升级部署

已安装环境更新到新版本：

    cd moonrise && git pull && bash scripts/install-app.sh && open /Applications/MoonRise.app

TCC 授权保持（MoonRiseSelfSign 签名不变）；屏幕配置、实例数据与配对不受影响。

## 维护约定

install-app.sh / make-cert.sh 行为或本手册验证锚点变化时，必须同步本手册与 docs/install.md——两处命令块同源，agent 依赖它们与现实一致。
