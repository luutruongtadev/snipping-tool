# Snipping Tool for macOS

![Snipping Tool app icon](macos/AppIcon.png)

A lightweight, open-source screenshot utility for macOS 14 (Sonoma) or later. The Rust core handles the in-memory image, crop and markup history, and PNG encoding. The native macOS bridge handles the UI, screen recording, global shortcut, and clipboard.

## Build and launch

Install [Rust](https://www.rust-lang.org/tools/install) and the Xcode Command Line Tools (`xcode-select --install`), then run on a Mac:

```sh
git clone https://github.com/luutruongtadev/snipping-tool.git
cd snipping-tool
./scripts/build-macos.sh
open "dist/Snipping Tool.app"
```

The script builds for the Mac's architecture and signs the app ad hoc by default. On the first capture, allow **Snipping Tool** under **System Settings → Privacy & Security → Screen & System Audio Recording**, then quit and reopen the app if prompted.

After rebuilding an ad hoc signed copy, macOS may ask for permission again. If capture is declined while the switch is on, quit Snipping Tool, toggle its permission off and back on, then launch the same `dist/Snipping Tool.app` you rebuilt. If you already have an Apple code-signing identity, set `SNIPPING_TOOL_SIGN_IDENTITY` to its name or hash when building to use the same identity across builds.

## Capture and edit

Press **⌘⇧S** to capture a region from any app while Snipping Tool is running. Closing the editor leaves the menu bar app and shortcut active. Quitting releases the shortcut. If another app has registered the same global shortcut, use **New Snip** from the menu bar.

- Choose **Region** or **Display**, then click **New Snip**. Both modes use the display under the pointer. Drag to choose a region and use **Esc** to cancel.
- After capturing an image, choose **Pen**, **Highlight**, **Arrow**, **Rectangle**, or **Crop**, then drag on the image.
- To add a label, click **Add Text**, then click where the text should appear on the image. Type the label and click **Add**.
- Use **Color** to set the color of your next annotation. The highlighter remembers its color separately. The same tools and colors are also available in the **Edit** menu.
- Use **Undo** and **Redo** to step through edits.
- **Copy Only** sends the edited PNG to the macOS clipboard and keeps the snip open.
- **Copy & Delete** copies the edited PNG and clears the app's cache after the clipboard write succeeds.
- **Delete** clears the app's cache. Clipboard contents are managed by macOS and survive deleting the snip.
- **Save PNG…** writes a file at the location you choose. Capturing and editing keep one snip in RAM. Closing the editor keeps it available from the menu bar. A successful new capture replaces it, and quitting clears it.

| Action | Shortcut while Snipping Tool is active |
| --- | --- |
| Capture region | ⌘N |
| Capture display | ⇧⌘N |
| Undo | ⌘Z |
| Redo | ⇧⌘Z |
| Copy Only | ⌘C |
| Copy & Delete | ⇧⌘C |
| Save PNG | ⌘S |

## Development

Run `cargo test --locked` to test the Rust image core on macOS or Linux. The app itself runs on macOS. Issues and pull requests are welcome. When reporting a capture issue, include the macOS version, Mac architecture, display arrangement, and capture mode.

Released under the [MIT License](LICENSE).

## Releasing

Push a version tag such as `v0.1.1` to build and publish the Universal macOS installer and its SHA-256 checksum under GitHub Releases. To build the installer in Actions without publishing a release, run **Release macOS** manually from a branch.
