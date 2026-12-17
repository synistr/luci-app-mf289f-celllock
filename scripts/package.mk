# Reuse the SDK package definition and install recipes on a standalone build host.
STANDALONE:=1
include Makefile
$(eval $(Package/$(PKG_NAME)))
INSTALL_DIR:=install -d -m 0755
INSTALL_BIN:=install -m 0755
INSTALL_DATA:=install -m 0644
PKG_BUILD_DIR:=$(WORK)
.PHONY: stage
stage:
	$(file >$(WORK)/postinst,$(Package/$(PKG_NAME)/postinst))
	$(file >$(WORK)/postrm,$(Package/$(PKG_NAME)/postrm))
	$(file >$(WORK)/name,$(PKG_NAME))
	$(file >$(WORK)/version,$(PKG_VERSION)-r$(PKG_RELEASE))
	$(file >$(WORK)/title,$(TITLE))
	$(file >$(WORK)/url,$(URL))
	$(file >$(WORK)/license,$(PKG_LICENSE))
	$(file >$(WORK)/depends,$(subst +,,$(DEPENDS)))
	$(call Build/Compile)
	$(call Package/$(PKG_NAME)/install,$(WORK)/root)
