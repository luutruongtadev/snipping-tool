#[cfg(target_os = "macos")]
mod bridge;

#[cfg(target_os = "macos")]
fn main() {
    const APP_ICON: &[u8] = include_bytes!("../macos/AppIcon.png");
    unsafe extern "C" {
        fn snip_run_app(icon_bytes: *const u8, icon_len: usize);
    }
    // AppKit runs on the initial thread and receives a static PNG buffer.
    unsafe { snip_run_app(APP_ICON.as_ptr(), APP_ICON.len()) };
}

#[cfg(not(target_os = "macos"))]
fn main() {
    eprintln!("Snipping Tool requires macOS 14 or later.");
}
