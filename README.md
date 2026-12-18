<div align="center">

<img src="capture-your-screen/Assets.xcassets/AppIcon.appiconset/icon_256x256@2x.png" width="112" alt="Capture Your Screen icon">

# Capture Your Screen

**A native macOS screenshot app that freezes the screen before you select, so menus and tooltips come out exactly as you saw them. Every capture is kept in a searchable, day-by-day history.**

[![Download](https://img.shields.io/github/v/release/mammut001/capture-your-screen?label=Download&style=for-the-badge&color=2f80ed)](https://github.com/mammut001/capture-your-screen/releases/latest)

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![Universal](https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-555)
![Notarized](https://img.shields.io/badge/notarized-by%20Apple-2ea44f)
![Auto-update](https://img.shields.io/badge/updates-automatic-2ea44f)
[![License: GPL v3](https://img.shields.io/badge/license-GPLv3-blue)](LICENSE)

</div>

<!--
  HERO MEDIA — record a 10–15s GIF/MP4 and save it as docs/media/hero.gif, then
  replace this comment with:
  <p align="center"><img src="docs/media/hero.gif" width="720" alt="Capturing a menu with Capture Your Screen"></p>
  Suggested shot: open an app menu → press ⌘⇧A → hover to snap to a window →
  Enter → Annotate → arrow + blur → Copy.
-->

<p align="center"><img src="docs/media/menu-bar-panel.png" width="420" alt="The Capture Your Screen menu bar panel: Screenshots and Clipboard tabs, search, Today and Yesterday filters, a date picker, and the captures in a two-column grid grouped by day"></p>

---

## Why another screenshot app?

**📸 It captures exactly what you see.**
Press the hotkey and the screen freezes instantly. Open menus, right-click menus, hover states and tooltips all stay put while you pick the area, so they don't vanish the moment you click.

**🪟 It snaps to windows without clicking.**
Move the pointer over any window and the selection snaps to it. Press Enter to capture, or drag to select a custom area.

**🗓️ It remembers every screenshot.**
Every capture goes into a history in the menu bar, grouped by day. Jump to any date on the calendar, step through the days you took screenshots, search, pin the ones you need, and copy any shot back to the clipboard with one click. Files are saved into dated folders you choose, and that folder can be in iCloud Drive.

**📋 It can remember what you copy, too.**
Turn on the Clipboard tab to keep the text, links and photos you copy, with a full-size preview, multi-select and export. Things that look like API keys are masked and kept off disk. [More below.](#clipboard-history)

**🔒 It's private by design.**
The app runs in the macOS sandbox. It has no accounts, no uploads and no analytics. Its only network access is the update check, which downloads a small `appcast.xml` from this repo's GitHub Releases. Your screenshots and clipboard history never leave your Mac.

## Clipboard history

Off until you turn it on, in the **Clipboard** tab of the menu bar panel.

<p align="center">
<img src="docs/media/clipboard.png" width="410" alt="The Clipboard tab: a list of copied photos, text and links on the left and a full-size preview of the selected photo on the right, with Copy, Export, pin and delete buttons">
<img src="docs/media/clipboard-secrets.png" width="410" alt="The Clipboard tab showing a copied API key, masked as sk-ant-••••••7f3a, with a notice that it isn't saved to disk and buttons Keep This One and Not a Secret">
</p>

- **Browse** with a list on the left and the full photo or full text on the right. Filter by Photos, Text or Links, search, and pin what you use often.
- **Get things out.** Select several items and export them to a folder, drag them out as files, or copy them all at once. Deleting can be undone.
- **Pause** recording whenever you like from the **⋯** menu, and list apps whose copies should never be recorded (Passwords, Keychain Access, 1Password and Bitwarden are on the list already).

### API keys and other secrets

Text that looks like an API key, token or private key, or a line like `DB_PASSWORD=…`, is treated differently:

- It's shown masked until you click **Reveal**, and search doesn't match the hidden part.
- It's kept **in memory only**: never written to disk, and gone after 10 minutes or when you quit. You can choose **Keep This One**, or **Not a Secret** if the guess is wrong.
- Export, drag and **Copy All** leave masked items out. Copying one back marks it as concealed for other clipboard managers.
- If an older version already saved something like this, the app lists it and offers to delete it.

This is pattern matching, so know what it **doesn't** protect:

- A key inside a screenshot or photo.
- A password or token with no recognizable format.
- The system clipboard itself. A copied key stays pasteable, and readable by other apps, until you copy something else.
- Copies already in Time Machine or other backups. If a key was exposed, revoke it and make a new one.
- Items you chose to keep. They're stored unencrypted, like the rest of the history.
- The app list is best effort: it goes by which app is in front, so a very quick switch can fool it.

## Features

- **Freeze-frame capture** built on ScreenCaptureKit
- **Hover-to-snap window selection** or free-form area selection
- **Post-capture panel**: Copy, Annotate, Share, or discard
- **Annotation editor**: arrows, text, rectangles, ellipses, numbered steps, pixelate and blur
- **Text recognition (OCR)** in the annotation editor, powered by the Vision framework on your Mac
- **Menu bar history** grouped by day, with a calendar, Today / Yesterday filters, search and pinning
- **Safe delete**: deleted screenshots go to the Trash, so they can be recovered
- **Clipboard history** (opt-in) with preview, multi-select, export, and protection for things that look like API keys
- **PNG or JPEG**, a custom save folder, a customizable global hotkey, and launch at login
- **Automatic updates** via [Sparkle](https://sparkle-project.org): a row in the menu bar panel tells you when a new version is out, and every update is signature-checked before it installs
- **Universal build** for Apple Silicon and Intel, signed and notarized by Apple

## Keyboard shortcuts

| Action | Keys |
|---|---|
| Start a capture (customizable) | <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>A</kbd> |
| Confirm the selection and open the action panel | <kbd>Return</kbd> |
| Skip the panel: copy **and** save right away | <kbd>⌘</kbd> <kbd>Return</kbd> |
| Cancel | <kbd>Esc</kbd> |
| In the action panel: Copy · Annotate · Share | <kbd>⌘</kbd> <kbd>C</kbd> · <kbd>⌘</kbd> <kbd>E</kbd> · <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>S</kbd> |
| In the menu bar panel: Settings · Quit | <kbd>⌘</kbd> <kbd>,</kbd> · <kbd>⌘</kbd> <kbd>Q</kbd> |
| On the Screenshots tab: take a screenshot | <kbd>Space</kbd> |
| On the Clipboard tab: browse · copy · select · export | <kbd>↑</kbd> <kbd>↓</kbd> · <kbd>Return</kbd> · <kbd>Space</kbd> · <kbd>⌘</kbd> <kbd>E</kbd> |

## Install

1. Download `capture-your-screen-<version>-macos.zip` from the [latest release](https://github.com/mammut001/capture-your-screen/releases/latest).
2. Unzip it and drag **capture-your-screen.app** into **Applications**.
3. Open it. A camera icon appears in the menu bar.
4. On the first capture, macOS asks for **Screen Recording** permission. Turn on **capture-your-screen** in **System Settings → Privacy & Security → Screen Recording**, then click **Restart** in the app's banner (or **Restart App** in the dialog).
5. Choose where screenshots are saved when prompted. `~/Pictures/Screenshots` or an iCloud Drive folder both work well.

From 1.4.0 on, the app updates itself, so you only install it by hand once.

> **Upgrading from 1.3.1 or earlier?** Those versions can't update themselves, so download the latest release once by hand. If you're coming from 1.2.x, macOS also asks for Screen Recording permission again, because 1.3.0 switched to Developer ID signing.

<details>
<summary><b>The Screen Recording switch is on, but the app still says it needs permission</b></summary>

macOS ties the permission to the app's code signature. If another copy of the app with a different signature (for example, a build you compiled yourself) was granted access, the switch you see belongs to that copy. Reset it and grant access again:

```bash
tccutil reset ScreenCapture doge.capture-your-screen
```

Then take a screenshot, turn the switch on when asked, and click **Restart**.
</details>

**Requirements:** macOS 14 Sonoma or later.

## Roadmap

- [ ] One-shot **Capture Text**: select an area and copy its text, with no image saved
- [ ] **Search history by the text inside screenshots**, for example to find "that error message from last week"
- [ ] Drag screenshots straight from the history into other apps
- [ ] Pin a screenshot to float above your windows

Ideas and bug reports are welcome in [Issues](https://github.com/mammut001/capture-your-screen/issues).

---

## For developers and automation: `capture-screen-helper`

The repo also ships a small, **read-only** command-line tool that reuses the app's ScreenCaptureKit pipeline. It lets scripts and AI agents (such as [Conveyor](https://github.com/mammut001/Conveyor)) take a screenshot safely.

```bash
capture-screen-helper --check-permission --json

capture-screen-helper --mode full-display --display main \
  --output /absolute/path/screenshot.png --json
```

It captures the main display to a PNG and prints JSON metadata to stdout (path, SHA-256, dimensions, display ID, timestamp). It deliberately does **not** move the mouse, type, control apps, upload, touch the clipboard, delete files or emit base64 image data. It is an observation primitive, not a computer-control tool.

If Screen Recording permission is missing, it returns a structured error instead of failing silently:

```json
{
  "ok": false,
  "error": "screen_recording_permission_required",
  "message": "Screen Recording permission is required.",
  "hint": "Open System Settings → Privacy & Security → Screen Recording"
}
```

A notarized universal binary is attached to each [release](https://github.com/mammut001/capture-your-screen/releases/latest). Supported flags: `--mode full-display`, `--display main`, `--output`, `--json` and `--check-permission`. Unsupported arguments exit non-zero with safe JSON.

## Build from source

```bash
git clone https://github.com/mammut001/capture-your-screen.git
cd capture-your-screen
open capture-your-screen.xcodeproj   # run the "capture-your-screen" scheme

bash scripts/build_helper.sh         # builds and self-tests the CLI helper
```

Debug builds use the bundle ID `doge.capture-your-screen.debug`, so running from Xcode never takes over the Screen Recording permission of the installed app.

To publish a release, bump `MARKETING_VERSION`, `CURRENT_PROJECT_VERSION` (X.Y.Z → X·10000 + Y·100 + Z, which Sparkle compares) and `helperVersion`, then run `scripts/release.sh`. It builds, signs, notarizes and writes `appcast.xml`. Upload the app zip, the helper and `appcast.xml` to the GitHub release.

The code is organized into `Capture/` (freeze-frame overlay and window snapping), `Annotation/` (editor, renderer, compositor), `MenuBar/` (history panel and settings) and `capture-screen-helper/` (the CLI tool). Real screen capture isn't exercised in headless CI, because macOS Screen Recording consent is interactive.

## License

Capture Your Screen is free software, released under the [GNU General Public License v3.0](LICENSE). You're free to use, study, modify and share it. If you distribute a modified version, it must stay under the GPL, with its source code available.
