# Changelog

## 1.0.0
- 首个版本：LuCI「服务 → AdGuard Home」菜单。
- 采用 Home Assistant 式 `docker_map`：安装 IPK 仅添加菜单，页面点击「安装」才部署 Docker 容器。
- 状态卡片、一键跳转管理页、手动更新黑白名单源。
- 安装脚本自动完成 dnsmasq 让位 53、v1.0.0 初始化、DoH 上游、EDNS/缓存、6 个可更新订阅源（gh-proxy 加速）。
