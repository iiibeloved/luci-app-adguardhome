# luci-app-adguardhome

iStoreOS / OpenWrt LuCI 插件：**Docker 版 AdGuard Home 一站式管理**。

设计理念与 iStoreOS 商城里的 Home Assistant 一致：

> **安装 IPK 只是在「服务」菜单下添加一个 AdGuard Home 页面，并不会立即部署容器。**
> 进入页面后选择配置目录、点击「安装」，才会真正拉取镜像并 `docker run` 部署。
> 这样固件可以默认自带该服务菜单，由用户按需决定是否启用安装。

## 功能

- 「服务 → AdGuard Home」菜单，CBI 配置页（基于 `luci.model.tasks.docker_map`）
- 页面内一键：**安装 / 升级·应用 / 启动 / 停止 / 重启 / 移除**，带任务日志
- 服务状态卡片：运行中 / 已安装未运行 / 未安装
- 一键跳转 AdGuard Home 管理页面（自动读取端口）
- 手动「立即更新黑白名单源」按钮（同步刷新全部订阅源）
- 实时显示版本、镜像、黑白名单规则数、自动更新间隔

## 安装后首次部署

1. 安装 IPK（opkg 或固件内置）。
2. 打开「服务 → AdGuard Home」。
3. 在「安装配置」中选择/填写**配置目录**（建议 NVMe 等大容量挂载盘，默认候选目录来自 iStoreOS quickstart 设置）。
4. 确认镜像、端口（管理 3000 / DNS 53）、账号密码、更新间隔。
5. 点击「安装」，等待任务完成（若容器已部署，按钮显示为「升级/应用」，用于按当前配置重新部署）。

安装脚本会自动完成：
- dnsmasq 让出 53（改为 5353，配置备份一次，保留本地 `.lan` 反向解析）
- `docker run` host 网络挂载 `work`/`conf` 目录，开机自启 `unless-stopped`
- AdGuard Home v1.0.0 首次向导初始化（DoH 上游 + fallback + EDNS + 100MB 缓存）
- 配置 3 黑名单 + 3 白名单订阅源（GitHub 源走 gh-proxy 加速），自动更新
- 首次刷新订阅源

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
sh scripts/build-ipk.sh
# 产物：dist/luci-app-adguardhome_1.0.0-1_all.ipk
```

## 目录结构

```
root/etc/config/adguardhome                     UCI 默认配置
root/usr/libexec/istorec/adguardhome.sh          安装/升级/状态/端口/刷新脚本
root/usr/lib/lua/luci/controller/adguardhome.lua 菜单与 RPC
root/usr/lib/lua/luci/model/cbi/adguardhome/config.lua  CBI 配置页
root/usr/lib/lua/luci/model/adguardhome.lua       磁盘路径发现
root/usr/lib/lua/luci/view/adguardhome/status.htm 状态/操作模板
```

## 许可

Apache-2.0
