# luci-app-adguardhome

iStoreOS / OpenWrt LuCI 插件：**Docker 版 AdGuard Home 一站式管理**。

设计理念与 iStoreOS 商城里的 Home Assistant 一致：

> **安装 IPK 只是在「服务」菜单下添加一个 AdGuard Home 页面，并不会立即部署容器。**
> 进入页面后选择配置目录、点击「安装」，才会真正拉取镜像并 `docker run` 部署。
> 这样固件可以默认自带该服务菜单，由用户按需决定是否启用安装。

## 功能

- 「服务 → AdGuard Home」菜单，CBI 配置页（基于 `luci.model.tasks.docker_map`）
- 页面内一键：**安装 / 升级·应用 / 启动 / 停止 / 重启 / 移除**，带任务日志
- 服务状态卡片：运行中 / 已安装未运行 / 未安装，实时显示 DNS 链路端口
- 一键跳转 AdGuard Home 管理页面（自动读取端口）
- 手动「立即更新黑白名单源」按钮（同步刷新全部订阅源）
- 实时显示版本、镜像、黑白名单规则数、自动更新间隔

## DNS 架构（v1.0.2 起）

```
客户端 → DHCP 自动拿到「路由器 LAN IP」:53 = dnsmasq（无 option 6 硬编码）
         ├─ 首选上游 127.0.0.1:<DNS 监听端口> → AdGuard Home（过滤）
         └─ AGH 无响应 → 223.5.5.5 / 119.29.29.29（strict-order 兜底）
AGH     → 公网 DoH（doh.pub / dns.alidns.com）
PTR     → 127.0.0.1:<PTR 上游端口>（默认跟随 dnsmasq 的 53）
```

要点：

- **dnsmasq 永远留在 53**，并且不写死任何 DHCP option 6 —— dnsmasq 会把自己的 LAN 地址自动通告给客户端。因此把路由器 LAN 从 `192.168.100.1` 改成 `192.168.6.1`、WAN 换成 PPPoE，DNS 一行都不用改。
- **AdGuard Home 不再是唯一 DNS 入口**，只是 dnsmasq 的一个上游。停用/卸载容器只会失去过滤，不会断网。
- 默认 DNS 监听端口 **5335**。**禁止 53**（dnsmasq 占用）和 **5353**（IANA mDNS，iStoreOS 的 avahi-daemon 占用，实测 AGH 绑不上 IPv4 导致过滤失效）。UI 会直接拒绝这两个值，脚本也会兜底。
- `noresolv=1` 让 dnsmasq 不读 WAN 下发的运营商 DNS，换网不受影响。

### 改端口后哪些地方会自动同步

`DNS 监听端口`（UCI `dns_port`）是**唯一数据源**。无论是首次安装、升级镜像，还是只点「升级/应用」重新应用配置，都会重新写入：

| 位置 | v1.0.1 及以前 | v1.0.2 |
|---|---|---|
| UCI `dns_port` | 用户输入 | 用户输入（唯一数据源） |
| 首次向导 `/control/install/configure` 的 `dns.port` | 写死 53 逻辑 | 使用 `dns_port` |
| `AdGuardHome.yaml` 的 `dns.port` | **只在 yaml 不存在时写一次，改端口不生效** | 每次「停容器 → 改 yaml → 启容器」强制同步 |
| `/control/dns_config` 的 `local_ptr_upstreams` | **写死 `127.0.0.1:5353`** | 每次按 `ptr_upstream_port` 重建，yaml 同步写入 |
| dnsmasq 上游 | 无（只把 dnsmasq 挪到 5353） | 每次重建 `server=127.0.0.1#<dns_port>` + 公共 DNS 兜底 |
| 状态页 | 不显示 | 显示 `dnsmasq:53 → AGH:<dns_port> · PTR:<ptr_port>` |

> 为什么要先停容器再改 yaml：运行中的 AGH 会把内存配置序列化回 yaml，直接改文件会被它覆盖。v1.0.2 的顺序保证新端口先被 AGH 读进内存，之后的 `/control/dns_config` 写回不会撤销它。

### 修改管理账号 / 管理密码

在「服务 → AdGuard Home」改「管理账号」或「管理密码」，保存后点一次「升级/应用」，新密码立即生效，可直接用它登录 `http://<路由器>:3000`。密码至少 8 个字符（AGH 的硬性要求，页面会校验）。

AdGuard Home 没有「修改密码」API，密码在 `AdGuardHome.yaml` 里是 bcrypt 哈希，OpenWrt 自带工具无法生成。因此插件会：先用 `/control/status` 验证当前凭据 → 不一致时停容器、删除 yaml 的 `users:` 段（AGH 官方密码重置流程）→ 重启后调用首次安装向导，由 AGH 自己生成新哈希 → 再用新凭据完成 DNS 与订阅配置。过滤规则、订阅源、上游 DNS、端口设置全部保留。若新密码不合法或向导失败，插件会回滚到改动前的凭据，不会出现「页面填了新密码却进不去管理页」。

### PTR 上游端口为什么默认不跟随 DNS 监听端口

`local_ptr_upstreams` 是 AGH 处理**局域网反向解析（PTR）**时转发的目标，必须指向知道 DHCP 主机名的 dnsmasq（53）。若指向 AGH 自己的监听端口，PTR 查询会回流到 AGH 形成自查询回环。所以：

- `PTR 反向解析上游端口` **留空 / `auto`**（默认）：自动跟随 dnsmasq 的实际端口（通常 53）。推荐。
- 填 **`dns`**：强制跟随 `DNS 监听端口`，即把 `local_ptr_upstreams` 写成 `127.0.0.1:<dns_port>`（严格同步，但有回环风险，仅用于特殊调试）。
- 填具体端口号：按填写值写入。

无论哪种取值，每次安装/升级都会同步到 yaml 和 `/control/dns_config`，不再有写死的 5353。

## 安装后首次部署

1. 安装 IPK（opkg 或固件内置）。
2. 打开「服务 → AdGuard Home」。
3. 在「安装配置」中选择/填写**配置目录**（建议 NVMe 等大容量挂载盘，默认候选目录来自 iStoreOS quickstart 设置）。
4. 确认镜像、管理端口 3000、DNS 监听端口 5335（输入框下方提示：默认 5335，禁止 53 与 5353，避免冲突）、账号密码、更新间隔。
5. 点击「安装」，等待任务完成（若容器已部署，按钮显示为「升级/应用」，用于按当前配置重新部署）。

安装脚本会自动完成：

- dnsmasq 保持 53，上游指向 `127.0.0.1#<dns_port>`，附公共 DNS 兜底（首次改动前备份 `/etc/config/dhcp`）
- `docker run` host 网络挂载 `work`/`conf` 目录，开机自启 `unless-stopped`
- AdGuard Home 首次向导初始化（DoH 上游 + fallback + 本地 PTR + EDNS + 100MB 缓存）
- 配置 3 黑名单 + 3 白名单订阅源（GitHub 源走 gh-proxy 加速），自动更新
- 首次刷新订阅源

### 从 v1.0.0 / v1.0.1 升级

旧版本 `prepare_dns()` 会把 dnsmasq 挪到 5353 却**不下发 DHCP DNS**，客户端会「能 ping 通 IP、打不开网页」。安装 v1.0.2 及以上的 IPK 后**必须点一次「升级/应用」**：脚本会删除 `dhcp.@dnsmasq[0].port`（恢复 53）、清掉旧的 option 6 硬编码、重建上游，并把 AGH 端口同步到 5335。之后客户端重新获取一次 DHCP 租约即可。

v1.0.2 起的 IPK **不再携带活的 `/etc/config/adguardhome`**：包内只有 `.default` 模板，`postinst`（opkg 安装）与 `uci-defaults`（固件首次开机）只在配置不存在时创建。（实测 `conffiles` 声明在 iStoreOS opkg 的强制重装下仍会被覆盖，故改用此方案。）v1.0.3 起还加了 `preinst`：opkg 升级会删除「旧包有、新包没有」的文件，`preinst` 在删除前把活动 UCI 备份到 `/tmp/adguardhome.uci.upgrade`，`postinst` 再原样还原，因此配置目录、管理密码、自定义端口在任何升级/降级路径下都不会丢。若设备曾被 v1.0.0/1.0.1 覆盖过 `config_path`，脚本会从容器挂载自动推断并写回 UCI，无需手工重填。

## 依赖

`luci-base`、`luci-lib-taskd`（含 `taskd`）、`docker`、`lsblk`——与 iStoreOS 自带 Home Assistant 插件一致。

## 固件集成

仓库路径与 `luci-app-menusort` 完全一致，可被 feeds / SDK 直接引用：

```
feeds.conf.default 中添加：
src-git adguardhome https://github.com/iiibeloved/luci-app-adguardhome.git

选中：
LuCI -> Applications -> luci-app-adguardhome
```

也可不依赖 SDK 直接产出 arch=all 的 IPK：

```sh
VERSION=1.0.3 sh scripts/build-ipk.sh
# 产物：dist/luci-app-adguardhome_1.0.3-1_all.ipk
```

推送 `v1.0.3` tag 后，`.github/workflows/build.yml` 会自动构建并发布 Release。固件仓库若做版本守卫，请把最低版本提到 **1.0.3**，避免旧逻辑被拉进构建。

## 验收清单（刷机 / 换主路由后）

1. 客户端 `ipconfig /renew` 后 DNS = 当前网关 IP（如 `192.168.6.1`），不是空、不是旧地址；
2. `nslookup doubleclick.net <网关>` 返回 `0.0.0.0`（过滤生效）；
3. 停掉 AGH 容器后仍能解析新域名并打开网页（兜底生效）；
4. 修改「DNS 监听端口」并点「升级·应用」后，yaml `dns.port`、`dns_config` 的 `local_ptr_upstreams`、dnsmasq `server=` 三处全部跟着变，且上网正常。

## 目录结构

```
root/etc/config/adguardhome.default           UCI 默认模板（安装时仅在配置不存在时创建）
root/etc/uci-defaults/99-adguardhome          固件首次开机创建默认配置
root/usr/libexec/istorec/adguardhome.sh          安装/升级/状态/端口/刷新脚本
root/usr/lib/lua/luci/controller/adguardhome.lua 菜单与 RPC
root/usr/lib/lua/luci/model/cbi/adguardhome/config.lua  CBI 配置页
root/usr/lib/lua/luci/model/adguardhome.lua       磁盘路径发现
root/usr/lib/lua/luci/view/adguardhome/status.htm 状态/操作模板
```

## 许可

Apache-2.0
