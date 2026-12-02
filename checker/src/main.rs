//! Walks the crashing thread of a minidump with Breakpad symbols and checks that the
//! crasher's call chain was recovered. Exit code 0 = PASS, 1 = FAIL.

use minidump::{Minidump, Module};
use minidump_unwind::{simple_symbol_supplier, Symbolizer};

/// Innermost first. Other frames (runtime, inlined) may sit between them.
const EXPECTED: &[&str] = &[
    "crash_level_3",
    "crash_level_2",
    "crash_level_1",
    "crash_entry",
    "crasher::main",
];

#[tokio::main(flavor = "current_thread")]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    let [_, dump_path, symbols_dir] = &args[..] else {
        eprintln!("usage: checker <minidump> <symbols-dir>");
        std::process::exit(2);
    };

    let dump = Minidump::read_path(dump_path).expect("failed to read minidump");
    let provider = Symbolizer::new(simple_symbol_supplier(vec![symbols_dir.into()]));
    let state = minidump_processor::process_minidump(&dump, &provider)
        .await
        .expect("failed to process minidump");
    let thread = &state.threads[state.requesting_thread.expect("no crashing thread")];

    // The highest module end approximates the address-space size the PAC mask is derived from.
    let max_module_end = state
        .modules
        .by_addr()
        .next_back()
        .map_or(0, |m| m.base_address() + m.size());
    println!(
        "{dump_path}: {:?} {:?}, highest module end {max_module_end:#x} ({} bits)",
        state.system_info.os,
        state.system_info.cpu,
        64 - max_module_end.leading_zeros(),
    );

    let mut names = Vec::new();
    for (i, frame) in thread.frames.iter().enumerate() {
        let module = frame.module.as_ref().map(|m| m.code_file()).unwrap_or_default();
        let module = module.rsplit(['/', '\\']).next().unwrap_or_default();
        let function = frame.function_name.as_deref().unwrap_or("?");
        println!(
            "  {i:2} {:<13} {:#018x} {module}!{function}",
            frame.trust.as_str(),
            frame.instruction
        );
        names.push(function);
    }

    // Ordered subsequence: each expected name must appear after the previous one.
    let mut rest = names.iter();
    let ok = EXPECTED.iter().all(|e| rest.any(|n| n.contains(e)));
    println!("{}", if ok { "PASS" } else { "FAIL" });
    std::process::exit(if ok { 0 } else { 1 });
}
