# pac-unwind-e2e

End-to-end reproduction for arm64 pointer-authentication (PAC) stripping in
`minidump-unwind`. A small app crashes with a known call stack and writes a
minidump. The same dump is then walked by rust-minidump 0.27.0 from crates.io
("stock") and by a local checkout with the fix ("patched").

## The bug

`ptr_auth_strip` (`minidump-unwind/src/arm64.rs`) derives its mask from
`max(2^47 - 1, highest module end)`. Android arm64 uses a 39-bit user address
space, so PAC signatures start at bit 39. The 47-bit floor keeps bits 39..46,
signed return addresses never match a module, and the stack is lost after the
first signed frame. The fix uses a 39-bit floor for Linux and Android. Modules
mapped higher (48-bit kernels) still widen the mask. Other OSes keep 47 bits.

## Layout

| Path | What |
|---|---|
| `crasher/` | Rust `main` → C `crash_entry` → `crash_level_1` → `crash_level_2` → `crash_level_3` (null write). The C code is built with `-mbranch-protection=standard` on arm64 Linux/Android, like Chromium and AOSP. The dump is written out of process with `minidumper-child`. Prints `pac_ret_active=0/1` (HWCAP_PACA) before crashing. |
| `checker/` | ~60 lines on `minidump-processor` + Breakpad symbols. Prints the crashing thread and PASSes if the five functions above appear in order. |
| `Makefile` | Builds, runs and collects a dump and symbols per case, then compares stock and patched. |

## Requirements

- GNU make, a POSIX shell (Git Bash works on Windows), Rust with the targets you build
- [`dump_syms`](https://github.com/mozilla/dump_syms): `cargo install dump_syms`
- Android: NDK, [`cargo-ndk`](https://github.com/bbqsrc/cargo-ndk), `adb` with a device connected, and
  `rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android i686-linux-android`.
  Builds target API 23 (`ANDROID_API=`), the first level whose bionic has `process_vm_readv`.
- rust-minidump with the fix checked out at `../rust-minidump` (override with `RUST_MINIDUMP=`)

## Usage

```sh
make android                # arm64-v8a by default; ANDROID_ABIS="arm64-v8a x86_64" on an emulator
make linux | macos | windows   # host targets; narrow with e.g. WINDOWS_TARGETS=x86_64-pc-windows-msvc
make check
```

`make check` prints one row per case. The full walks are in `out/<case>/stock.txt` and `out/<case>/patched.txt`:

```
CASE                               PAC  STOCK  PATCHED
android-arm64-v8a                  1    FAIL   PASS
x86_64-pc-windows-msvc             0    PASS   PASS
```

## Expected results

The PAC column tells you whether a case can tell stock and patched apart.
Without signed return addresses both must PASS; that is the regression check.

| Case | Return addresses signed | Highest module | Stock 0.27.0 | Patched |
|---|---|---|---|---|
| `android-arm64-v8a` on an ARMv8.3+ CPU (e.g. Pixel 8, Galaxy S23) | yes | ~2^39 | **FAIL** | PASS |
| `android-arm64-v8a` on a CPU without PAC | no | ~2^39 | PASS | PASS |
| `android-armeabi-v7a`, `android-x86`, `android-x86_64` | no | | PASS | PASS |
| `aarch64-unknown-linux-gnu`, 48-bit VA kernel, PAC CPU | yes | ~2^48 | PASS | PASS |
| `aarch64-unknown-linux-gnu`, 39-bit VA kernel, PAC CPU | yes | ~2^39 | **FAIL** | PASS |
| other Linux targets, macOS (arm64 apps are not arm64e), Windows | no | | PASS | PASS |

## Observed results

| Case | Device / host | PAC | Stock 0.27.0 | Patched |
|---|---|---|---|---|
| `android-arm64-v8a` | Galaxy S23 (SM-S911B) | 1 | **FAIL** | PASS |
| `x86_64-pc-windows-msvc` | Windows 11 x64 | 0 | PASS | PASS |
| `i686-pc-windows-msvc` | Windows 11 x64 | 0 | PASS | PASS |

On the S23, stock leaves PAC bits in every saved return address
(`0x0000205c87c8b944` instead of `0x0000005c87c8b944`). Frames
`crash_level_2` → `crasher::main` resolve to no module and the walk ends in
garbage. Patched recovers the full chain down to `_start_main`.

Not run yet: Linux, macOS, Windows arm64, Android x86_64 (emulator).

## Known issues

- 32-bit Android (`armeabi-v7a`, `x86`) produces no dump because of a
  `crash-handler` bug: it hardcodes `RTLD_NEXT` as `-1`, which is `RTLD_DEFAULT`
  on 32-bit bionic (`RTLD_NEXT` is `0xfffffffe` there). Using `libc::RTLD_NEXT`
  fixes it; that was verified on the S23 with a locally patched copy. 32-bit ARM
  has no PAC, so these are control cases only.
- macOS: `minidump-writer` 0.12 records the main executable without a path (seen on
  macOS 26.7.3: it reads dyld's `imageFilePath` and silently drops the read error),
  so the dump names its debug file `<Unknown>` and symbols are not found under
  `crasher/`. The Makefile also stores the macOS symbols as
  `out/symbols/<Unknown>/<debug id>/<Unknown>.sym`. Address and unwinding were
  unaffected: the module sits at the right base with the right size.
- The fix is also covered by `test_frame_pointer_ptr_auth_strip_android` in
  `minidump-unwind/src/arm64_unittest.rs`, which needs no device.
