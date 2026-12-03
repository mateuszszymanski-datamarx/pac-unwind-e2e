# End-to-end check for arm64 pointer authentication (PAC) stripping in rust-minidump.
#
#   make android                 build + run on the adb device, collect dump and symbols (all ABIs)
#   make android-arm64-v8a       same, one ABI
#   make linux | macos | windows build + run on this host (the targets must run here)
#   make <target-triple>         same, one target
#   make check                   walk every collected dump with stock and patched rust-minidump
#
# Needs GNU make, a POSIX shell, cargo and dump_syms; cargo-ndk and adb for Android.

RUST_MINIDUMP ?= ../rust-minidump
OUT           ?= out
CARGO         ?= cargo
DUMP_SYMS     ?= dump_syms
ADB           ?= adb
ANDROID_DIR   ?= /data/local/tmp/pac-e2e
# minidump-writer needs process_vm_readv, which bionic has from API 23 (cargo-ndk defaults to 21).
ANDROID_API   ?= 23

# Also buildable: x86_64 (emulator only), armeabi-v7a and x86. The 32-bit ABIs produce no dump yet:
# crash-handler (<= 0.8.1) passes -1 as RTLD_NEXT, which is RTLD_DEFAULT on 32-bit bionic, so the
# crash reporter finds its own pthread_create interposer and panics.
ANDROID_ABIS    ?= arm64-v8a
LINUX_TARGETS   ?= x86_64-unknown-linux-gnu i686-unknown-linux-gnu aarch64-unknown-linux-gnu armv7-unknown-linux-gnueabihf
MACOS_TARGETS   ?= aarch64-apple-darwin x86_64-apple-darwin
WINDOWS_TARGETS ?= x86_64-pc-windows-msvc i686-pc-windows-msvc aarch64-pc-windows-msvc
HOST_TARGETS    := $(LINUX_TARGETS) $(MACOS_TARGETS) $(WINDOWS_TARGETS)
ANDROID_CASES   := $(addprefix android-,$(ANDROID_ABIS))

triple.arm64-v8a   := aarch64-linux-android
triple.armeabi-v7a := armv7-linux-androideabi
triple.x86_64      := x86_64-linux-android
triple.x86         := i686-linux-android

# dump_syms input: the PDB on Windows, the unstripped binary on Linux/Android. On macOS the dSYM
# has names and lines but CFI lives only in the binary (__unwind_info/__eh_frame), so pass both:
# dump_syms merges files with the same debug id. Its "[ERROR] CFI" line for the dSYM is expected.
debug_file = $(addprefix crasher/target/$1/release/,$(if $(findstring windows,$1),crasher.pdb,$(if $(findstring apple,$1),crasher.dSYM crasher,crasher)))

# shortcut: minidump-writer 0.12 records the macOS main executable without a path (seen on macOS 26.7.3),
# so the dump names its debug file "<Unknown>". Store the symbols under that name too; drop once fixed upstream.
# Written to a file, not piped: dump_syms 2.3.9 with two inputs hangs if stdout closes early (| head).
unknown_alias = $(DUMP_SYMS) -o $(OUT)/$1/crasher.sym $(call debug_file,$1) 2>/dev/null && id=$$(head -1 $(OUT)/$1/crasher.sym | cut -d' ' -f4) && mkdir -p "$(OUT)/symbols/<Unknown>/$$id" && cp $(OUT)/$1/crasher.sym "$(OUT)/symbols/<Unknown>/$$id/<Unknown>.sym"

# The checker built against a local rust-minidump checkout instead of crates.io 0.27.0.
patch_flags = $(foreach c,minidump minidump-common minidump-processor minidump-unwind breakpad-symbols,--config 'patch.crates-io.$c.path="$(RUST_MINIDUMP)/$c"')

.PHONY: help android linux macos windows check checker clean $(ANDROID_CASES) $(HOST_TARGETS)

help:
	@sed -n '2,9p' Makefile

android: $(ANDROID_CASES)
linux:   $(LINUX_TARGETS)
macos:   $(MACOS_TARGETS)
windows: $(WINDOWS_TARGETS)

$(ANDROID_CASES): android-%:
	cd crasher && $(CARGO) ndk -t $* -P $(ANDROID_API) build --release
	mkdir -p $(OUT)/$@ $(OUT)/symbols
	$(ADB) shell mkdir -p $(ANDROID_DIR)
	$(ADB) push crasher/target/$(triple.$*)/release/crasher $(ANDROID_DIR)/crasher
	$(ADB) shell "cd $(ANDROID_DIR) && chmod 755 crasher && rm -f crash.dmp && CRASHER_DUMP=crash.dmp ./crasher" > $(OUT)/$@/run.log || true
	$(ADB) pull $(ANDROID_DIR)/crash.dmp $(OUT)/$@/crash.dmp
	$(DUMP_SYMS) -s $(OUT)/symbols crasher/target/$(triple.$*)/release/crasher

$(HOST_TARGETS):
	cd crasher && $(if $(findstring apple,$@),CARGO_PROFILE_RELEASE_SPLIT_DEBUGINFO=packed) $(CARGO) build --release --target $@
	mkdir -p $(OUT)/$@ $(OUT)/symbols
	rm -f $(OUT)/$@/crash.dmp
	CRASHER_DUMP=$(OUT)/$@/crash.dmp crasher/target/$@/release/crasher > $(OUT)/$@/run.log || true
	$(DUMP_SYMS) -s $(OUT)/symbols $(call debug_file,$@)
	$(if $(findstring apple,$@),$(call unknown_alias,$@))

checker:
	$(CARGO) build --release --manifest-path checker/Cargo.toml --target-dir checker/target/stock
	$(CARGO) build --release --manifest-path checker/Cargo.toml --target-dir checker/target/patched $(patch_flags)

check: checker
	@printf '%-34s %-4s %-6s %s\n' CASE PAC STOCK PATCHED
	@for d in $(OUT)/*/; do \
	  c=$$(basename $$d); [ "$$c" = symbols ] && continue; \
	  if [ ! -f $$d/crash.dmp ]; then printf '%-34s no dump, see %srun.log\n' $$c $$d; continue; fi; \
	  pac=$$(sed -n 's/^pac_ret_active=//p' $$d/run.log); \
	  checker/target/stock/release/checker $$d/crash.dmp $(OUT)/symbols > $$d/stock.txt 2>&1 && s=PASS || s=FAIL; \
	  checker/target/patched/release/checker $$d/crash.dmp $(OUT)/symbols > $$d/patched.txt 2>&1 && p=PASS || p=FAIL; \
	  printf '%-34s %-4s %-6s %s\n' $$c "$${pac:-?}" $$s $$p; \
	done

clean:
	rm -rf $(OUT) crasher/target checker/target
