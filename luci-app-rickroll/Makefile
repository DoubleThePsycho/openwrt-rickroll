include $(TOPDIR)/rules.mk

LUCI_TITLE:=LuCI support for the Rickroll captive-portal decoy
LUCI_DEPENDS:=+luci-base +rickroll
LUCI_PKGARCH:=all
# luci.mk would otherwise advertise the LuCI project as maintainer and homepage.
LUCI_MAINTAINER:=DoubleThePsycho <27337177+DoubleThePsycho@users.noreply.github.com>
LUCI_URL:=

PKG_VERSION:=0.1.0
PKG_RELEASE:=5

PKG_LICENSE:=Unlicense
PKG_MAINTAINER:=DoubleThePsycho <27337177+DoubleThePsycho@users.noreply.github.com>

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
