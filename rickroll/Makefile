include $(TOPDIR)/rules.mk

PKG_NAME:=rickroll
PKG_VERSION:=0.1.0
PKG_RELEASE:=4

PKG_LICENSE:=Unlicense
PKG_MAINTAINER:=DoubleThePsycho <27337177+DoubleThePsycho@users.noreply.github.com>

include $(INCLUDE_DIR)/package.mk

define Package/rickroll
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Rickroll captive-portal Wi-Fi decoy
  DEPENDS:=+firewall4 +uhttpd +uhttpd-mod-ucode +ucode +ucode-mod-fs +jsonfilter
  PKGARCH:=all
endef

define Package/rickroll/description
  Broadcasts a few open, isolated decoy Wi-Fi networks with rotating names.
  Anyone who joins gets a captive-portal-style page that plays a video you
  supply. Needs no captive-portal daemon: it only uses dnsmasq, the firewall
  and uhttpd that are already on the router.
  The video is NOT included in this package: set media_path in
  /etc/config/rickroll (or use luci-app-rickroll).
endef

define Package/rickroll/conffiles
/etc/config/rickroll
/etc/rickroll/names.txt
endef

define Build/Prepare
endef

define Build/Configure
endef

define Build/Compile
endef

define Package/rickroll/install
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/etc/config/rickroll $(1)/etc/config/rickroll
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/etc/init.d/rickroll $(1)/etc/init.d/rickroll
	$(INSTALL_BIN) ./files/etc/init.d/rickroll-guard $(1)/etc/init.d/rickroll-guard
	$(INSTALL_DIR) $(1)/etc/rickroll
	$(INSTALL_DATA) ./files/etc/rickroll/names.txt $(1)/etc/rickroll/names.txt
	$(INSTALL_DIR) $(1)/etc/hotplug.d/dhcp
	$(INSTALL_BIN) ./files/etc/hotplug.d/dhcp/95-rickroll $(1)/etc/hotplug.d/dhcp/95-rickroll
	$(INSTALL_DIR) $(1)/usr/libexec/rickroll
	$(INSTALL_BIN) ./files/usr/libexec/rickroll/apply $(1)/usr/libexec/rickroll/apply
	$(INSTALL_DATA) ./files/usr/libexec/rickroll/isolation.sh $(1)/usr/libexec/rickroll/isolation.sh
	$(INSTALL_DATA) ./files/usr/libexec/rickroll/lock.sh $(1)/usr/libexec/rickroll/lock.sh
	$(INSTALL_BIN) ./files/usr/libexec/rickroll/render $(1)/usr/libexec/rickroll/render
	$(INSTALL_BIN) ./files/usr/libexec/rickroll/rotate $(1)/usr/libexec/rickroll/rotate
	$(INSTALL_BIN) ./files/usr/libexec/rickroll/status $(1)/usr/libexec/rickroll/status
	$(INSTALL_DIR) $(1)/usr/share/rickroll
	$(INSTALL_DATA) ./files/usr/share/rickroll/portal.html $(1)/usr/share/rickroll/portal.html
	$(INSTALL_DATA) ./files/usr/share/rickroll/media.uc $(1)/usr/share/rickroll/media.uc
endef

define Package/rickroll/postinst
#!/bin/sh
if [ -z "$${IPKG_INSTROOT}" ]; then
	/etc/init.d/rickroll enable
	/etc/init.d/rickroll-guard enable
	# Start now so procd registers the config-change trigger; with
	# enabled=0 (the default) "apply" does nothing.
	/etc/init.d/rickroll start
fi
exit 0
endef

define Package/rickroll/prerm
#!/bin/sh
if [ -z "$${IPKG_INSTROOT}" ]; then
	if ! /usr/libexec/rickroll/apply remove; then
		# apk deletes the package files even though this script fails, so keep
		# what is needed to finish the teardown later.
		mkdir -p /etc/rickroll/teardown &&
			( cd /usr/libexec/rickroll && cp apply lock.sh isolation.sh /etc/rickroll/teardown/ )
		echo "rickroll: TEARDOWN FAILED: the decoy network is (partly) still configured." >&2
		echo "rickroll: see 'logread -e rickroll', fix the cause, then run:" >&2
		echo "rickroll:     sh /etc/rickroll/teardown/apply remove" >&2
		exit 1
	fi
	/etc/init.d/rickroll disable
	/etc/init.d/rickroll-guard disable
fi
exit 0
endef

$(eval $(call BuildPackage,rickroll))
