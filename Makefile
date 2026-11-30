# platform: host-agnostic -- GNU make 3.81 (10.9's /usr/bin/make) or later: no .ONESHELL, $(file ...) or !=
# spec: build/build-lib.sh -- `make` builds the library tree into OUT on 10.9 with the system's clang
#       and SDK and nothing installed; the release build (build/build-lib.sh) runs this same make with clang22,
#       the pinned SDK and the variables below, then adds its release-only steps
CC = clang
SDK =
AR = ar
ARFLAGS = rcs
NM = nm
ARCHS = x86_64
TARGET_FLAGS = -mmacosx-version-min=10.9
LIPO = lipo
LINK_FLAGS =
MP_MAKEFLAGS =
REPRO_FLAGS =
OBJC_BRIDGE_FLAGS =
OUT = out
WORK = obj
INSTALL_NAME = /usr/local/mavergreen/recaulk/lib/libRecaulkSystem.dylib

# platform: each value reaches build-tree.sh's environment single-quoted, so a path holding a space stays whole;
#           naming MAKE through this variable, not in the recipe itself, keeps `make -n` from running the recipe
shq = '$(subst ','\'',$(1))'
TREE_ENV = CC=$(call shq,$(CC)) SDK=$(call shq,$(SDK)) AR=$(call shq,$(AR)) ARFLAGS=$(call shq,$(ARFLAGS)) \
  NM=$(call shq,$(NM)) ARCHS=$(call shq,$(ARCHS)) TARGET_FLAGS=$(call shq,$(TARGET_FLAGS)) \
  LIPO=$(call shq,$(LIPO)) LINK_FLAGS=$(call shq,$(LINK_FLAGS)) MP_MAKEFLAGS=$(call shq,$(MP_MAKEFLAGS)) \
  REPRO_FLAGS=$(call shq,$(REPRO_FLAGS)) OBJC_BRIDGE_FLAGS=$(call shq,$(OBJC_BRIDGE_FLAGS)) \
  OUT=$(call shq,$(OUT)) WORK=$(call shq,$(WORK)) INSTALL_NAME=$(call shq,$(INSTALL_NAME)) MAKE=$(call shq,$(MAKE))

all:
	$(TREE_ENV) sh build/build-tree.sh

clean:
	OUT=$(call shq,$(OUT)) WORK=$(call shq,$(WORK)); rm -rf "$${OUT:?}" "$${WORK:?}"

.PHONY: all clean
