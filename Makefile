#
# Copyright (C) 2026 luci-app-adguardhome
#
# This is free software, licensed under the Apache License, Version 2.0
#

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-adguardhome
PKG_VERSION:=1.0.3
PKG_RELEASE:=1
PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=iiibeloved

LUCI_TITLE:=LuCI AdGuard Home 管理
LUCI_DESCRIPTION:=服务菜单一站式管理 Docker 版 AdGuard Home：页面配置目录并点击安装即自动部署，支持状态查看、一键跳转与订阅源手动更新。
LUCI_DEPENDS:=+luci-base +luci-lib-taskd +docker +lsblk
LUCI_PKGARCH:=all

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
