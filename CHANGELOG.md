# Changelog

## Next

- fix: 修复从菜单栏打开或重新唤起设置窗口时被其它 App 或全屏空间遮挡
- feat: 屏幕管理页新增打开系统设置显示器面板的按钮
- feat: 通用页新增「⌘Q 仅关闭设置窗口」开关（默认开启）

## 0.4.1 - 20261214

- fix: 修改屏幕窗口选择预设后联动填充规格
- feat: 修改与添加屏幕窗口给出系统设置分辨率指引

## 0.4.0 - 20261214

- feat: 推送 v* tag 时由 GitHub Actions 构建 Universal App 并以固定自签名发布 Release
  - 新增 scripts/package-app.sh 作为本机安装与 CI 共用的 App 组装入口，版本元数据迁到 assets/Info.plist
  - 本机安装与发行版共用自签身份 MoonRiseSelfSign，两侧切换不改变 TCC 授权

## 0.3.0 - 20261210

- feat: 设置窗口新增「关于」页并在菜单栏提供直达入口
  - 关于页展示应用图标、版本、项目简介、仓库/发版/许可链接与第三方致谢
  - 菜单栏「关于 MoonRise」经 SwiftUI openSettings 打开设置并直达该页
- docs: 统一核心介绍为将任意 Moonlight 设备变为 Mac 扩展屏

## 0.2.0 - 20261210

- feat: 重构 Sunshine 页安装交互，安装窗口内完成版本选择、下载与换装
- feat: 支持结束非 MoonRise 管理的 Sunshine 进程
  - 手动扫描外部与遗留孤儿进程，逐进程确认后先 SIGTERM 再按需 SIGKILL
