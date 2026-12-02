use std::path::PathBuf;

extern "C" {
    fn crash_entry(depth: i32) -> i32;
    fn pac_ret_active() -> i32;
}

fn main() {
    // minidumper-child re-executes this binary as the crash reporter without our
    // arguments, so the output path comes from the (inherited) environment.
    let out = PathBuf::from(std::env::var_os("CRASHER_DUMP").unwrap_or_else(|| "crash.dmp".into()));

    let _reporter = minidumper_child::MinidumperChild::new()
        .on_minidump(move |buffer, _path| {
            std::fs::write(&out, buffer).expect("failed to write minidump");
        })
        .spawn()
        .expect("failed to start crash reporter");

    // Only the app process gets here.
    println!("pac_ret_active={}", unsafe { pac_ret_active() });
    unsafe { crash_entry(0) };
}
