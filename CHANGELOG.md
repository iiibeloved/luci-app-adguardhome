# Changelog

## v1.0.2

- **修复（会导致断网的缺陷）**：旧版 `prepare_dns()` 把 dnsmasq 挪到 5353 却从未下发 DHCP DNS，客户端只能拿到 IP/网关、拿不到 DNS，表现为「局域网正常、能 ping 通公网 IP、打不开网页」。现在 dnsmasq 永久留在 53，DHCP 自动通告路由器 LAN 地址，改 LAN IP / 换 PPPoE 均无需改 DNS。
- **新增 DNS 冗余**：dnsmasq 上游改为 `127.0.0.1#<dns_port>`（AdGuard Home）+ `223.5.5.5` / `119.29.29.29` 兜底，配合 `noresolv=1` / `strictorder=1`。停用或卸载 AGH 只会失去过滤，不会断网。
- **端口单一数据源**：`dns_port` 成为唯一端口来源，每次 `install` / `upgrade` / `reconfigure` 都同步到首次向导、`AdGuardHome.yaml` 的 `dns.port`、`/control/dns_config` 的 `local_ptr_upstreams`、dnsmasq 的 `server=`。旧版只在 yaml 不存在时写一次端口，改端口后不生效；`local_ptr_upstreams` 更是写死 `127.0.0.1:5353`。
- **YAML 同步顺序修正**：先停容器 → 改 yaml → 启容器 → 再调 API，避免运行中的 AGH 把内存配置写回文件、覆盖新端口。
- **端口校验**：默认 DNS 端口由 53 改为 5335；UI 与脚本均拒绝 53（dnsmasq）与 5353（IANA mDNS / avahi-daemon），并处理与管理页面端口冲突。
- **新增** `ptr_upstream_port` 选项：留空/`auto` 自动跟随 dnsmasq 端口（默认 53，PTR 反查正确）；`dns` 强制跟随 `dns_port`；也可填具体端口。
- **新增** `reconfigure` 时同样刷新 dnsmasq 上游；状态卡片显示当前 DNS 链路端口；脚本新增 `dnsport` 动作。
- **文档**：README 补充 DNS 架构、端口同步表、旧版升级步骤与验收清单。
- **修复（升级丢配置，实机安装测试发现）**：实测 opkg 升级 / `--force-reinstall` 会覆盖 `/etc/config/adguardhome`，即便声明了 `conffiles` 也同样被覆盖，导致 `config_path` 清空、自定义管理密码被重置，页面点「安装」报 `config path is empty`。现改为：包内只提供 `/etc/config/adguardhome.default` 模板、不再携带活配置；`postinst`（opkg 安装）与 `uci-defaults`（固件首次开机）仅在配置不存在时创建，永不覆盖用户设置。脚本另在 `config_path` 为空时从容器挂载自动推断并写回 UCI，兼容已被旧包覆盖过的设备。
- 自检新增「包内无活 UCI 文件 / postinst 幂等 / uci-defaults / config_path 恢复」检查。
- 旧的 `dist/luci-app-adguardhome_1.0.0-1_all.ipk` 已移除，请一律使用 v1.0.2 及以上 Release 产物。

## v1.0.1

- 修复：顶层「服务 → AdGuard Home」菜单改为单行 `entry()` 注册，
  使 `luci-app-menusort` 1.0.8 及更早版本也能扫描到并参与排序（占位不再固定不动）。
- 说明：菜单结构、页面与功能完全不变，仅调整源码排版；menusort 1.0.9 起已原生支持跨行写法。

## 1.0.0
- 首个版本：LuCI「服务 → AdGuard Home」菜单。
- 采用 Home Assistant 式 `docker_map`：安装 IPK 仅添加菜单，页面点击「安装」才部署 Docker 容器。
- 状态卡片、一键跳转管理页、手动更新黑白名单源。
- 安装脚本自动完成 dnsmasq 让位 53、v1.0.0 初始化、DoH 上游、EDNS/缓存、6 个可更新订阅源（gh-proxy 加速）。
