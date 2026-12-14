fn main() {
    println!("cargo:rerun-if-changed=macos/App.m");
    println!("cargo:rerun-if-changed=macos/Bridge.h");

    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        cc::Build::new()
            .file("macos/App.m")
            .flags(["-fobjc-arc", "-fblocks", "-mmacosx-version-min=14.0"])
            .warnings(true)
            .compile("snipping_appkit");
        for framework in [
            "AppKit",
            "Carbon",
            "CoreGraphics",
            "CoreText",
            "Foundation",
            "ScreenCaptureKit",
            "UniformTypeIdentifiers",
        ] {
            println!("cargo:rustc-link-lib=framework={framework}");
        }
        println!("cargo:rustc-link-lib=objc");
    }
}
