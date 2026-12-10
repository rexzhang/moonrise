# Changelog

## Next

## 0.2.0 - 20261210

- feat: 重构 Sunshine 页安装交互，安装窗口内完成版本选择、下载与换装
- feat: 支持结束非 MoonRise 管理的 Sunshine 进程
  - 手动扫描外部与遗留孤儿进程，逐进程确认后先 SIGTERM 再按需 SIGKILL
