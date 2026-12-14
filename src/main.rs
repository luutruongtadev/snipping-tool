#[cfg(target_os = "macos")]
mod bridge;

#[cfg(target_os = "macos")]
fn main() {
    unsafe extern "C" {
        fn snip_run_app();
    }
    // The AppKit event loop must run on the initial thread.
    unsafe { snip_run_app() };
}

#[cfg(not(target_os = "macos"))]
fn main() {
    eprintln!("Snipping Tool requires macOS 14 or later.");
}
