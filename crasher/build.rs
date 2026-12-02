fn main() {
    let mut build = cc::Build::new();
    build.file("src/crash.c").opt_level(0);

    let arch = std::env::var("CARGO_CFG_TARGET_ARCH").unwrap();
    let os = std::env::var("CARGO_CFG_TARGET_OS").unwrap();
    if arch == "aarch64" && (os == "linux" || os == "android") {
        // Sign return addresses like Chromium and AOSP do on arm64 Linux/Android.
        build.flag("-mbranch-protection=standard");
    }
    if !build.get_compiler().is_like_msvc() {
        build.flag("-fno-omit-frame-pointer");
    }

    build.compile("crash");
    println!("cargo:rerun-if-changed=src/crash.c");
}
