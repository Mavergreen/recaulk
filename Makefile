# platform: host-agnostic -- GNU make 3.81 (10.9's /usr/bin/make) or later: no .ONESHELL, $(file ...) or !=
# spec: build/build-lib.sh -- `make` builds the library tree into OUT on 10.9 with the system's clang
#       and SDK and nothing installed; the release build (build/build-lib.sh) runs this same make with clang22,
#       the pinned SDK and the variables below, then adds its release-only steps
CC = clang
# platform: make test's C++ compiler: clang's C++ driver, beside CC; a CC that is not clang or a path to one (gcc, cc)
#           gives gcc++ or cc++, so set CXX with it
CXX = $(CC)++
SDK =
AR = ar
ARFLAGS = rcs
NM = nm
# spec: build/tree-lib.sh recaulk_hide_internal -- cctools' nmedit (10.9's command-line tools have it)
NMEDIT = nmedit
ARCHS = x86_64
TARGET_FLAGS = -mmacosx-version-min=10.9
LIPO = lipo
LINK_FLAGS =
MP_MAKEFLAGS =
REPRO_FLAGS =
OBJC_BRIDGE_FLAGS =
OUT = out
WORK = obj
INSTALL_NAME = @rpath/libRecaulkSystem.dylib

# platform: each value reaches build-tree.sh's environment single-quoted, so a path holding a space stays whole;
#           naming MAKE through this variable, not in the recipe itself, keeps `make -n` from running the recipe
shq = '$(subst ','\'',$(1))'
TREE_ENV = CC=$(call shq,$(CC)) SDK=$(call shq,$(SDK)) AR=$(call shq,$(AR)) ARFLAGS=$(call shq,$(ARFLAGS)) \
  NM=$(call shq,$(NM)) NMEDIT=$(call shq,$(NMEDIT)) ARCHS=$(call shq,$(ARCHS)) TARGET_FLAGS=$(call shq,$(TARGET_FLAGS)) \
  LIPO=$(call shq,$(LIPO)) LINK_FLAGS=$(call shq,$(LINK_FLAGS)) MP_MAKEFLAGS=$(call shq,$(MP_MAKEFLAGS)) \
  REPRO_FLAGS=$(call shq,$(REPRO_FLAGS)) OBJC_BRIDGE_FLAGS=$(call shq,$(OBJC_BRIDGE_FLAGS)) \
  OUT=$(call shq,$(OUT)) WORK=$(call shq,$(WORK)) INSTALL_NAME=$(call shq,$(INSTALL_NAME)) MAKE=$(call shq,$(MAKE))

# spec: README.md "Building from a clone" -- make test hands a test the tree it reads (RECAULK_TREE, RECAULK_WORK)
#       and the tools make built it with; built.sh picks the phase, so RECAULK_TEST_PHASE is left unset
TEST_ENV = $(TREE_ENV) CXX=$(call shq,$(CXX)) RECAULK_TREE=$(call shq,$(OUT)) RECAULK_WORK=$(call shq,$(WORK))

# platform: build/lib.sh exports MAVERICKS_ROOT, and one from another checkout would make tree-lib.sh build, guard
#           and test that checkout instead of this one, so every recipe unsets it
all:
	unset MAVERICKS_ROOT; $(TREE_ENV) sh build/build-tree.sh

clean:
	unset MAVERICKS_ROOT; OUT=$(call shq,$(OUT)) WORK=$(call shq,$(WORK)) sh build/build-tree.sh --clean

test: all
	unset MAVERICKS_ROOT RECAULK_TEST_PHASE; $(TEST_ENV) sh build/run-plain-tests.sh tests/plain-tests.txt

check: test
	unset MAVERICKS_ROOT RECAULK_TEST_PHASE; $(TEST_ENV) sh build/run-plain-tests.sh tests/plain-tests.txt check

.PHONY: all clean test check
