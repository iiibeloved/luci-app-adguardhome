# Changelog

## v1.0.1

- 修复：顶层「服务 → AdGuard Home」菜单改为单行 `entry()` 注册，
  使 `luci-app-menusort` 1.0.8 及更早版本也能扫描到并参与排序（占位不再固定不动）。
- 说明：菜单结构、页面与功能完全不变，仅调整源码排版；menusort 1.0.9 起已原生支持跨行写法。

## 1.0.0
- 首个版本：LuCI「服务 → AdGuard Home」菜单。
- 采用 Home Assistant 式 `docker_map`：安装 IPK 仅添加菜单，页面点击「安装」才部署 Docker 容器。
- 状态卡片、一键跳转管理页、手动更新黑白名单源。
- 安装脚本自动完成 dnsmasq 让位 53、v1.0.0 初始化、DoH 上游、EDNS/缓存、6 个可更新订阅源（gh-proxy 加速）。
