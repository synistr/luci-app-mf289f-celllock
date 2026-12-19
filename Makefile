ifndef STANDALONE
include $(TOPDIR)/rules.mk
endif

PKG_NAME:=luci-app-mf289f-celllock
PKG_VERSION:=0.3.0
PKG_RELEASE:=1
PKG_LICENSE:=MIT
PKG_BUILD_DEPENDS:=luci-base/host

ifndef STANDALONE
include $(INCLUDE_DIR)/package.mk
endif

define Package/luci-app-mf289f-celllock
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LTE cell selection for ZTE MF289F
  URL:=https://github.com/synistr/luci-app-mf289f-celllock
  PKGARCH:=all
  DEPENDS:=+luci-base +rpcd +bash +coreutils-timeout +curl +flock +jsonfilter +sms-tool +uqmi
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
endef

define Build/Compile
	po2lmo ./po/de/mf289f-celllock.po $(PKG_BUILD_DIR)/mf289f-celllock.de.lmo
endef

define Package/luci-app-mf289f-celllock/conffiles
/etc/config/mf289f_celllock
endef

define Package/luci-app-mf289f-celllock/install
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_DATA) ./root/etc/config/mf289f_celllock $(1)/etc/config/
	$(INSTALL_DIR) $(1)/etc/init.d $(1)/usr/sbin $(1)/usr/libexec/mf289f-celllock $(1)/usr/libexec/rpcd
	$(INSTALL_BIN) ./root/etc/init.d/mf289f-cell-ui $(1)/etc/init.d/
	$(INSTALL_BIN) ./root/usr/sbin/mf289f-cell-ui $(1)/usr/sbin/
	$(INSTALL_BIN) ./root/usr/libexec/mf289f-celllock/worker $(1)/usr/libexec/mf289f-celllock/
	echo '$(PKG_VERSION)-r$(PKG_RELEASE)' > $(1)/usr/libexec/mf289f-celllock/version
	$(INSTALL_DATA) ./root/usr/libexec/mf289f-celllock/*.sh $(1)/usr/libexec/mf289f-celllock/
	$(INSTALL_BIN) ./root/usr/libexec/rpcd/mf289f.celllock $(1)/usr/libexec/rpcd/
	$(INSTALL_DIR) $(1)/usr/share/luci/menu.d $(1)/usr/share/rpcd/acl.d
	$(INSTALL_DATA) ./root/usr/share/luci/menu.d/*.json $(1)/usr/share/luci/menu.d/
	$(INSTALL_DATA) ./root/usr/share/rpcd/acl.d/*.json $(1)/usr/share/rpcd/acl.d/
	$(INSTALL_DIR) $(1)/www/luci-static/resources/view/network $(1)/usr/lib/lua/luci/i18n
	$(INSTALL_DATA) ./htdocs/luci-static/resources/view/network/* $(1)/www/luci-static/resources/view/network/
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/mf289f-celllock.de.lmo $(1)/usr/lib/lua/luci/i18n/
endef

define Package/luci-app-mf289f-celllock/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	if [ "$${PKG_UPGRADE}" = 1 ]; then
		if /etc/init.d/mf289f-cell-ui enabled; then
			/etc/init.d/mf289f-cell-ui restart || exit 1
		else
			/etc/init.d/mf289f-cell-ui stop
		fi
	fi
	rm -f /tmp/luci-indexcache.*
	/etc/init.d/rpcd reload
}
exit 0
endef

define Package/luci-app-mf289f-celllock/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	rm -f /tmp/luci-indexcache.*
	/etc/init.d/rpcd reload
}
exit 0
endef

$(eval $(call BuildPackage,luci-app-mf289f-celllock))
