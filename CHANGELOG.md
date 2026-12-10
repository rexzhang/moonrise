# Changelog

## Next

## 0.3.0 - 20261210

- feat: 设置窗口新增「关于」页并在菜单栏提供直达入口
  - 关于页展示应用图标、版本、项目简介、仓库/发版/许可链接与第三方致谢
  - 菜单栏「关于 MoonRise」经 SwiftUI openSettings 打开设置并直达该页
- docs: 统一核心介绍为将任意 Moonlight 设备变为 Mac 扩展屏

## 0.2.0 - 20261210

- feat: 重构 Sunshine 页安装交互，安装窗口内完成版本选择、下载与换装
- feat: 支持结束非 MoonRise 管理的 Sunshine 进程
  - 手动扫描外部与遗留孤儿进程，逐进程确认后先 SIGTERM 再按需 SIGKILL
