mz0380-objs := lib/mz0380.o

obj-m += mz0380.o

# User/DKMS entry (KBUILD_EXTMOD unset). kbuild sets KBUILD_EXTMOD when it
# includes this Makefile — do not define "all" there or kbuild recurses.
ifeq ($(KBUILD_EXTMOD),)

.DEFAULT_GOAL := all

KVERSION ?= $(shell uname -r)
KERNEL_VER := $(if $(KERNELRELEASE),$(KERNELRELEASE),$(KVERSION))
VERSION_HDR := lib/mz0380-version.h
KBUILD_DIR = /lib/modules/$(KERNEL_VER)/build
MODULE_OUTPUT_DIR := $(CURDIR)/build

# Kernels built with clang (e.g. CachyOS) need the module built with the
# LLVM toolchain too, whatever compiler variables DKMS injects.
KERNEL_IS_CLANG := $(shell grep -s '^CONFIG_CC_IS_CLANG=y' $(KBUILD_DIR)/.config 2>/dev/null)
ifneq ($(KERNEL_IS_CLANG),)
  $(info Auto-detected Clang-built kernel, forcing LLVM toolchain)
  KBUILD_CC = CC=clang LLVM=1
endif

# Inline (not scripts/sync-version-header.sh): DKMS/AUR source trees ship without scripts/.
$(VERSION_HDR): version
	@VERSION="$$(head -n 1 version | tr -d '[:space:]')"; \
	printf '%s\n' \
		'/* Auto-generated from version — do not edit manually. */' \
		'#ifndef MZ0380_VERSION_H' \
		'#define MZ0380_VERSION_H' \
		'' \
		"#define MZ0380_DRV_VERSION_STRING \"$$VERSION\"" \
		'' \
		'#endif /* MZ0380_VERSION_H */' \
		> "$(VERSION_HDR)"

all: $(VERSION_HDR)
	@# kbuild writes its .o/.cmd next to the sources, so stage the sources into
	@# build/ and build there; the source tree stays clean and everything
	@# (objects, mz0380.ko, Module.symvers) lands under build/. DKMS reads
	@# build/mz0380.ko (BUILT_MODULE_LOCATION).
	@mkdir -p "$(MODULE_OUTPUT_DIR)/lib"
	@# cp -u only adds, so prune staged sources deleted/renamed in lib/.
	@for f in "$(MODULE_OUTPUT_DIR)/lib"/*.c "$(MODULE_OUTPUT_DIR)/lib"/*.h; do \
		[ -e "$$f" ] || continue; \
		[ -e "lib/$${f##*/}" ] || rm -f "$$f"; \
	done
	@cp -u Makefile "$(MODULE_OUTPUT_DIR)/Makefile"
	@cp -u lib/*.c lib/*.h "$(MODULE_OUTPUT_DIR)/lib/"
	@ulimit -n 1048576 2>/dev/null || ulimit -n 65536 2>/dev/null || ulimit -n 4096 2>/dev/null || true; \
	$(MAKE) -j1 -C "$(KBUILD_DIR)" M="$(MODULE_OUTPUT_DIR)" $(KBUILD_CC) modules

clean:
	rm -rf "$(MODULE_OUTPUT_DIR)"

load: all
	@# insmod does not pull dependencies: load what modpost recorded first.
	D=$$(modinfo -F depends ./build/mz0380.ko | tr ',' ' '); [ -z "$$D" ] || sudo modprobe -a $$D
	sudo insmod ./build/mz0380.ko $(LOAD_ARGS)

unload:
	@# Plain rmmod refuses while the video or ALSA device is open. Never rmmod -f.
	sudo rmmod mz0380 || { \
		echo "module busy - holders of the capture devices:"; \
		sudo fuser -v /dev/video* /dev/snd/* || true; \
		echo "PipeWire holds the nodes without any app open: use scripts/mz0380-cli.sh --unload"; \
		exit 1; }
	sync

dvtimings:
	v4l2-ctl --get-dv-timings

endif
