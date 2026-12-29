# Overlook

Overlook is a macOS-native remote console for GL.iNet GLKVM / Comet-style KVM devices.

If you spend time in BIOS/UEFI, bootloaders, headless servers, or "the machine that's *just* out of reach", Overlook aims to make the remote console feel like a first-class Mac app.

![Overlook connected to a Linux machine](docs/images/overlook-window.png)

## Contents

- [Features](#features)
- [Requirements and supported devices](#requirements-and-supported-devices)
- [Install](#install)
- [Quick start](#quick-start)
- [Using Overlook](#using-overlook)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Settings](#settings)
- [Troubleshooting](#troubleshooting)
- [Security](#security)
- [Development](#development)
- [Changes from upstream](#changes-from-upstream)
- [License](#license)

---

## Features

- **Copy text from the screen**: select text on the live video and Overlook reads it with Apple Vision, on your Mac. Or press `⇧⌘T`, drag a box, and the text is on your clipboard. See [Copy text from the screen](#copy-text-from-the-screen-ocr).
- **Paste to the target**: `⇧⌘V` types your Mac's clipboard into the target, and `⌥⇧⌘V` types it slowly for BIOS and boot screens. See [Paste to the target](#paste-to-the-target).
- **Snippets**: named pieces of text, with keys, combinations and pauses, typed into the target from **Keyboard › Type Snippet**. See [Snippets](#snippets).
- **Low-latency video** over WebRTC, with live stream stats and a connection log. See [Stream stats and the connection log](#stream-stats-and-the-connection-log).
- **Screenshots and recordings** of the whole screen or a region you choose. See [Screenshots and recordings](#screenshots-and-recordings).
- **Several KVMs at once**: one window per KVM, nicknames, and a LAN address and a Tailscale name for the same KVM, with video kept on the network you chose. See [Several KVMs at once](#several-kvms-at-once).
- **Shortcuts and links**: connect to a saved KVM from the Shortcuts app, Siri or an `overlook://` link, disconnect it, or take a screenshot. See [Connect from Shortcuts or a link](#connect-from-shortcuts-or-a-link).
- **Full screen and window modes**: [Fit this Mac](#fit-this-mac) EDIDs, [full-screen controls](#full-screen-controls), [Window Size](#window-size), [Float on Top](#float-on-top), [clean view](#clean-view) for meetings, and [view only](#view-only).
- **Keyboard**: `⌘C` and `⌘V` go to the target, [macOS shortcuts](#macos-shortcuts-on-the-target) such as `⌘Tab` can too, and [Send Ctrl+Alt+Delete](#send-ctrlaltdelete), Alt+Tab, the Windows key, Caps Lock and [the KVM's own shortcuts](#the-kvms-own-shortcuts) from the Keyboard menu.
- **Target reboots**: the session stays up while the target has no picture, and Tap Boot Key gets you into the BIOS. See [When the target reboots](#when-the-target-reboots).
- **Power**: wake machines on the KVM's network with Wake-on-LAN, and turn the target on, off or reset it through the KVM's ATX board, from the **Power** menu. See [Power](#power).
- **Files on the KVM**: upload files to the KVM's storage (or drop them on the video), have the KVM download one from a URL, download them, mount a disk image on the target, or share the storage with the target as a USB drive. See [Files on the KVM](#files-on-the-kvm).
- **Notifications** when a KVM disconnects, its picture comes back after a reboot, or a long paste or an upload finishes, while you're in another app or window. See [Notifications](#notifications).
- **Per-KVM settings** aligned with GLKVM's web UI, and this Mac's settings in one window. See [Settings](#settings).
- **Sync between Macs**: saved KVMs, snippets and settings kept the same on every Mac through a file in iCloud Drive, or moved with Export and Import. See [Sync between Macs](#sync-between-macs).

---

## Requirements and supported devices

### Supported devices

Overlook is built around GL.iNet's GLKVM / Comet HTTP and WebRTC stack. It's tested with the **GL.iNet GL-RM10 (Comet Pro)**, and should work with any GLKVM-compatible KVM that serves Janus signaling at `wss://<host>:<port>/janus/ws`.

- Connect on the local network, or from anywhere over a VPN such as Tailscale (by MagicDNS name, `*.ts.net` name or 100.x address).
- The KVM's video mode must be **WebRTC**. Its **WebRTC (Native)** mode isn't supported; Overlook says so if it meets it.
- Other makers' KVMs, such as Sipeed's NanoKVM, aren't supported yet.

### Requirements

- macOS 14+ (deployment target in project is macOS 14.0).
- Xcode (use the repository's `Overlook.xcodeproj`).
- Network access to your KVM device.

---

## Install

### WebRTC dependency

Overlook uses the Swift Package:

- `https://github.com/stasel/WebRTC` (pinned in `Package.resolved`)

### Build

1. Open `Overlook.xcodeproj` in Xcode.
2. Select the `Overlook` scheme.
3. Build + Run.

Product → Test (`⌘U`) runs the unit tests in `OverlookTests`; from a shell,
`xcodebuild -project Overlook.xcodeproj -scheme Overlook -destination 'platform=macOS' test`.
The tests run inside the app and use scratch defaults suites and an in-memory keychain stand-in,
so they leave your saved devices, settings and keychain alone.

### Install a build in /Applications

`scripts/install-local.sh` builds the Release configuration signed with your Team, checks the
signature, quits any running copy (a window that is recording asks first), and installs the app as
`/Applications/Overlook.app`, then opens it. Options: `--to ~/Applications` installs elsewhere,
`--no-open` doesn't open it, `--check` builds and checks the signature without installing, and
`--help` lists them. The build log is in `build/release-local/build.log`. The Xcode equivalent is
Product → Archive, then Distribute App → Custom → Copy App, and dragging the exported
`Overlook.app` into Applications.

The Team comes from `Config/Local.xcconfig` (`DEVELOPMENT_TEAM`; see
`Config/Local.xcconfig.example`). With it the app is signed with your Apple Development identity
and the hardened runtime, and keeps one identity from build to build, so macOS keeps its
permissions (Accessibility, Input Monitoring, Microphone) and keychain items across installs. The
script checks that the app was signed for that Team, with the hardened runtime and without the
ad-hoc build's library-validation exception. Without a Team the build would be ad-hoc: its
signature changes with every build, so after each install the login keychain asks again whether
Overlook may read its saved device tokens and passwords. The script refuses that build unless
given `--ad-hoc`.

---

## Quick start

### 1) Discover or add a device

Overlook finds KVMs by Bonjour and by sweeping the Mac's own Ethernet and Wi-Fi networks, and lists only hosts that answer as a GLKVM. You can also add one by address.

From the main window:

- Click **Scan** to search your network. While it runs, the panel shows a progress bar, the network being checked and how far through it the scan is ("Checking 192.168.0.0/24: 118 of 253"), what the scan is doing and how many KVMs it has found, and each KVM as it is found, marked Saved or New. **Cancel scan** stops it.
- Or click **Manual Connect…** to enter a host name or IP address, with a port if it isn't 443.
- **Edit…** next to a saved device gives it a nickname and more addresses (a LAN address and a Tailscale name, say), and **Always type slowly to this KVM** (see [Paste to the target](#paste-to-the-target)).

From the menu bar:

- Use the Overlook status item to scan and connect quickly.

### 2) Connect

Select a device, then click **Connect** (the last address used), or pick an address from **Connect ▾**.

On connect, Overlook will:

- Check the device's certificate. The first one seen is remembered; a different one later is refused with a warning.
- Sign in (a saved token or password, or the password prompt). A KVM with two-factor sign-in on asks for the 6-digit code from your authenticator app as well.
- Start WebRTC video (and audio, if on), and the keyboard and mouse link.
- If you connected through a new address whose certificate matches a saved device, ask "This is <device>": **Add address** or **Keep separate**.
- If the KVM's EDID was fitted for another Mac's screen, offer **Refit for this Mac**.

### 3) Control the target

Once connected:

- Mouse movement, clicks, dragging, and scroll are forwarded.
- Keyboard is captured and forwarded.
- `⌘C` and `⌘V` go to the target; Overlook's own shortcuts are listed in [Keyboard shortcuts](#keyboard-shortcuts).
- `⌘` pressed and let go on its own taps the target's Windows (Super) key, which opens the Start menu on Windows. A `⌘` used in a shortcut or a click sends no tap. To turn the tap off for a KVM (a Linux desktop whose launcher it opens, say), clear **Pressing ⌘ alone taps the Windows key** in its **Edit…** sheet; that's kept on this Mac and syncs between Macs.
- Full screen makes this Mac the target's monitor; see [Full-screen controls](#full-screen-controls).

---

## Using Overlook

### Copy text from the screen (OCR)

OCR selection works like Live Text for the target's screen: turn it on, click or drag on the video, and Overlook reads the text with Apple Vision and shows it for you to copy. Recognition runs on your Mac.

It's handy for one-time passwords, serial numbers, IP and MAC addresses, terminal output from machines with no clipboard, and text in pre-boot screens.

![OCR selection on, with the text it found outlined on the video](docs/images/ocr-selection.png)

#### Enable OCR mode

You can enable OCR mode from:

- The toolbar's OCR button (a magnifying glass over text).
- The full-screen toolbar or controls bar (see [Full-screen controls](#full-screen-controls)).
- **Edit › Toggle OCR Selection**, or `⇧⌘C` (also while keys are being sent to the target).
- The menu bar item's **Enable OCR**.

When OCR mode is enabled:

- Overlook captures video frames from the WebRTC stream.
- It periodically detects text regions and overlays bounding boxes.

#### Select text

OCR selection supports two gestures:

- **Click:** OCR a small region around the click point.
- **Drag a rectangle:** OCR the selected region.

Overlook then shows a "Recognized Text" sheet where you can:

- Copy the recognized text to your macOS clipboard.
- Close the sheet.

If the area holds no text, a "No text found" notice appears in the bottom-right corner instead of the sheet.

#### Notes and limitations

- OCR accuracy depends on resolution, compression, font size, and contrast.
- OCR is currently tuned for English but uses automatic language detection.
- OCR works even when the remote machine has no clipboard support.

### Copy text from an area

For grabbing a few lines without turning OCR mode on: drag a box, and its text goes straight to your Mac clipboard.

#### Start it

- Press `⇧⌘T` (also while keys are being sent to the target).
- Click the toolbar button with the text-viewfinder icon, next to the OCR selection button (also in the full-screen controls bar).
- Choose **Capture › Copy Text from Area**.

It is available while connected with video showing, and greyed out otherwise. Starting it turns OCR mode off and cancels a capture-region selection; any open side panel closes.

#### Drag a box

- The video dims slightly and a hint at the top says "Drag over text to copy it · Esc to cancel".
- Keyboard, mouse and scroll input to the target are paused from the moment it starts until you let go of the mouse button (or cancel), so the drag never reaches the remote machine.
- **Esc** cancels with no notice. So does starting it again (`⇧⌘T`, the toolbar button or the menu item) while the box is up.
- A click without a drag, or a box smaller than 8 × 8 video pixels, cancels quietly too.

#### When you let go

- The dimming goes and input to the target resumes at once; the text is read from the newest video frame at the stream's full resolution.
- The text goes on your Mac clipboard as plain text, one line per line read (blank lines dropped).
- A notice in the bottom-right corner says **Copied N lines**, quotes the first line (cut short with "…" if it is long), and has a **Show text** link that opens the Recognized Text sheet with everything that was copied.
- If the box holds no text, the notice says **No text found** and your clipboard is left as it was. If recognition fails, the notice says **Text recognition failed** with the reason, and the clipboard is left as it was too.

### Paste to the target

`⇧⌘V`, or **Edit › Paste Clipboard to Target**, types your Mac's clipboard into the target through the KVM's text-entry API. It works while connected, whether or not keys are going to the target.

It's handy for commands, URLs, password manager output (use responsibly), and short scripts or config snippets.

`⌥⇧⌘V`, or **Edit › Paste Slowly to Target** (right below Paste Clipboard to Target), types the clipboard slowly: the KVM waits longer between keys, for BIOS and boot screens that drop keys typed at full speed. It goes through the same queue as a paste, with the same question past 2,000 characters and the same **Stop** button.

To type slowly to one KVM every time, click **Edit…** next to it in the Connections panel and turn on **Always type slowly to this KVM**. Every paste and [snippet](#snippets) to that KVM is then slow. The setting is kept on this Mac, for that saved KVM.

#### Tips

- The device types the text at its own pace (a few milliseconds per key), so a long paste takes a while to arrive. Overlook sends it in parts of up to 512 characters (128 when typing slowly), one after another, and a second `⇧⌘V` waits for the first to finish.
- Past 2,000 characters Overlook asks first, with how long the typing will take. While a paste is typed, the window shows its progress and a **Stop** button; disconnecting stops it too.
- Characters the target's keymap has no key for (emoji, for example) are skipped by the device.
- For best reliability in BIOS/UEFI or slow boot environments, paste smaller chunks, and use **Paste Slowly to Target**.

### Screenshots and recordings

- **Screenshot** (camera button, `⇧⌘S`): saves the frame on screen as a PNG at the stream's native resolution.
- **Record** (record button, `⇧⌘R`): saves the received stream as it plays. The button's menu picks what is kept — **Video and Audio** or **Video Only** (`.mp4`, H.264 by default or HEVC) or **Audio Only** (`.m4a`, AAC).
- Files land in `~/Pictures/Overlook` and `~/Movies/Overlook` under timestamped names (folders and codec are in Settings › Capture); a toast with **Show** appears after each save.
- **Capture region** (dashed-rectangle button): Drag a rectangle on the screen to only capture a portion of the window in screenshots and recordings. The region lasts until you turn it off or quit Overlook.

#### Time-lapse

A time-lapse takes one picture of the target's screen every few seconds, so you can watch a long install or a reboot without sitting in front of it. Start one with **Time-lapse…** at the bottom of the record button's menu, or **Capture › Time-lapse…**, while the window shows video. The sheet asks:

- **One picture every** 1 to 3600 seconds (10 by default).
- **Save as**: **Video** (the default) or **Images**. A video plays **Video speed** pictures per second (10 by default); the line beside it says how long an hour of pictures plays for, "(1 h → 36 s)" with the defaults.
- **Stop**: **When I stop it** (the default), **After 15 minutes**, **After 1 hour**, **After 4 hours**, or **When the picture comes back after No Signal**, which takes one more picture 2 seconds after the target's picture is back and then stops.
- **Skip pictures when nothing changed** (off): a picture that looks the same as the last one kept is left out.

The sheet also says whether the pictures are of the whole screen or the capture region, and where they're saved. Overlook remembers your choices on this Mac.

A video goes in the Recordings folder as "Rack 3 time-lapse 2026-12-02 14.05.mp4", H.264 or HEVC as Settings › Capture says, with no sound. Images go in a new folder of that name in the Screenshots folder, as 00001.png, 00002.png and so on. Each picture is the frame a screenshot would save at that moment, capture region included, whether or not the window can be seen.

While it runs, a clock with "42 · 7:00" (pictures kept · time since it started) sits next to the record button, in the toolbar and in the full-screen controls bar; click it to stop. **Capture › Stop Time-lapse** does the same. A time-lapse can run alongside a recording. Disconnecting, closing the window (which asks first, as it does while recording) or quitting stops it and saves what was taken. Once it's saved, a toast with **Show** appears, and, if turned on in **Settings › General › Notifications**, a notification: "Time-lapse of Rack 3 saved: Rack 3 time-lapse 2026-12-02 14.05.mp4." A time-lapse that took no pictures saves nothing.

### Files on the KVM

The KVM has storage of its own. The toolbar's drive button (also in the full-screen controls bar, and View › Show Files Panel) opens the **Files** panel, which shows what's on it, how much space is used, and the files themselves with their sizes and dates.

- **Upload…**, or drop files on the panel, copies files from your Mac to the KVM, one at a time, with progress, speed and a Stop button. A name already on the KVM gets a number ("debian 2.iso"). Folders aren't uploaded; drop the files in them. An upload carries on with the panel closed (the drive button shows a dot), and one that stops partway is removed from the KVM.
- **Drop files on the video** to upload them without opening the panel. While you drag files over a connected window's video, it shows **Upload to the KVM** with the file's name and size (or "3 files"), and when every file is a disk image, **Upload and mount as CD** (.iso) or **Upload and mount as USB stick** (.img, .bin, .raw) beside it. The one under the pointer lights up; drop there. The files upload just as they do from the panel, and "Upload and mount" mounts the image once it's on the KVM, as **Mount** does. Drag out of the window or press Esc to cancel. Folders can't be dropped (drop the files in them), and nothing can while the storage is shared with the target. Nothing is sent to the target, so it works in view only too.
- **Download from URL…** has the KVM download a file from the web straight into its storage; nothing passes through your Mac. Paste the address (http or https); **Save as** fills in with the file's name from the address, which you can change, and a name already on the KVM gets a number. Tick **Mount it when it's done** to mount a disk image once it's there, the way **Mount** would, and **Allow a server whose certificate isn't trusted** for a server with a self-signed certificate. The download shows in the panel like an upload, with its progress, speed and a Stop button; stopping it deletes the part already downloaded, and if it fails the panel shows the KVM's reason. The server has to say how big the file is, or the KVM won't download it.
- The download button saves a file to your Downloads folder, numbered if the name is taken there. **Show in Finder** (magnifying glass) points at it.
- The trash button deletes a file from the KVM, after asking.
- **Mount** (on .iso, .img, .bin and .raw files) gives the target the image as a CD/DVD (the default for .iso) or a USB stick, read-only or writable, as if you'd plugged it in: install an OS, or boot a rescue disk. One image at a time; mounting another ejects the first. **Eject** unplugs it.
- **Share with the target as a USB drive** plugs the whole storage into the target instead, so the target can read and write its files. While it's shared, the KVM can't change the files, so the panel's file buttons are off; eject the drive on the target before you turn sharing off. Sharing and a mounted image can't be on at once.
- Before Overlook unplugs a drive from the target (turning sharing off, **Eject**, or mounting another image in place of the one mounted), it reminds you to eject the drive on the target first, as unplugging one the target is writing to can lose files. Tick **Never show me this again** to go straight ahead from then on.
- **Erase Storage…** formats the storage, deleting every file on it, after asking.

Mounting an image and sharing the storage each need a USB function the KVM has off out of the box (its USB CD-ROM drive and USB storage drive). The panel says when one is off and offers to turn it on; the target sees its keyboard and mouse disconnect and reconnect for a moment while the KVM changes it.

### Several KVMs at once

Each window is a console of its own. **File › New Window** (`⌘N`) opens another, disconnected, to connect to a second KVM. A KVM is open in one window at a time: connecting to one that is already open brings its window forward. Keyboard and mouse go only to the window in front, and switching windows releases anything held on the KVM you left. The Capture and View menus act on the window in front; the menu bar acts on the window you used last.

Clicking Overlook's menu bar item lists your KVMs. **Connect** opens one in the window you used last if that window is free, and in a new window if it isn't. Every KVM that is connected shows a picture of its screen on the left, taken from its video every 5 seconds, **Disconnect**, which disconnects its own window, and **Show**, which brings that window forward; Show is greyed out for a KVM with no window open. A KVM whose firmware has an update says so in orange, and the menu bar item has an orange dot. **New Window** opens another console window. Forget or remove a KVM in a window's Connections panel, and scan from a window's Connections panel or the menu bar menu. Right-click the item for the menu bar menu.

<img src="docs/images/menu-bar.png" alt="Overlook's menu bar list: two connected KVMs, each with Show and Disconnect, one marked Update available: V1.10.3 release1, New Window and Quit, and an orange dot on the menu bar icon" width="350">

The menu bar menu lists every connected window under **Connected**, with a checkmark on the one it acts on and **● rec** after any that is recording; choosing another brings its window forward and makes it the one acted on. **Save Screenshot**, **Start/Stop Recording** and **Disconnect** *device* below the list act on that window only.

Closing a window disconnects it. If it is recording, Overlook asks first; stopping saves the recording so far.

Audio plays from the active window only (the one in front, or the one you used last) unless **Settings › Audio › Play audio from** is set to **All windows**. The setting is the same for every window and takes effect at once; the other windows stay connected, muted, and still record their audio. The microphone always goes to the active window only.

### Sound

The speaker in the toolbar (also in the full-screen controls bar) mutes and unmutes the KVM's sound in this window; it's crossed out while muted. The arrow beside it opens a volume slider with the level in percent and a **Mute** checkbox. Moving the slider while muted unmutes, and unmuting at zero sets it to 50%. Both are kept for each saved KVM on this Mac and sync between Macs; a KVM that isn't saved keeps them until you disconnect. They change only what you hear: recordings and time-lapses keep the KVM's sound at full level, and the microphone isn't affected. The button is greyed out while disconnected, or while **Settings › Audio** has Audio off.

A window you can't see (minimized, on another desktop, or covered by other windows) doesn't draw its video, which saves CPU and GPU. Everything else carries on: audio, recording, screenshots and stream stats, and the picture is current the moment the window comes back.

### Connect from Shortcuts or a link

A link opens Overlook and connects to a saved KVM, from a browser, a script (`open "overlook://connect?device=Linux%20KVM"`), a note or anything else that opens links:

```
overlook://connect?device=<nickname>&via=<address>
```

- `device` is the KVM's nickname, in any case, or one of its saved addresses.
- `via` is optional: one of that KVM's saved addresses. Without it, the link connects through the address used last, as **Connect** does.
- It connects without asking, in a new window, or brings the KVM's window forward if it is already open. If Overlook wasn't running, its first window takes the connect.
- Links reach saved KVMs only. A name or address that isn't saved shows "No saved KVM named …" and connects nowhere.

**Edit…** in the Connections panel shows a saved KVM's link under its addresses; **Copy Link** puts it on the clipboard.

The Shortcuts app has four Overlook actions, each with a KVM to choose from your saved ones:

- **Connect to KVM**: opens Overlook and connects, as a link does. Its optional **Address** picks one of the KVM's saved addresses.
- **Disconnect KVM**: disconnects the KVM's window.
- **Take Screenshot of KVM**: saves a screenshot of the KVM's window, as **Capture › Save Screenshot** does.
- **Wake Target**: has the KVM send Wake-on-LAN to a machine on its wake list, as **Power › Wake Target** does. Its optional **Machine** is a name on the list; without it, the KVM's default machine is woken (see [Power](#power)).

Disconnect, Take Screenshot and Wake Target stop with a message when the KVM isn't connected. Siri knows them too: "Connect to Linux KVM in Overlook", "Disconnect Linux KVM in Overlook", "Take a screenshot of Linux KVM in Overlook".

### Full-screen controls

In full screen the video fills the screen below the notch, and the controls are out of sight. There are two ways to reach them:

- **With the pointer: push it to the top of the screen.** The menu bar, the title bar and the toolbar slide down together, over the video, as in Safari, Xcode or Finder. They stay while the pointer is on them, so the toolbar's buttons can be clicked, and slide away when it leaves. The toolbar takes no room from the video. (In relative mode, release a captured pointer with `⌃⌥` first.)
- **With the keyboard: press `⌃⌥⌘B`**, or choose **View › Show Full-Screen Controls**. A bar with the same controls (Connections, capture, OCR, the log and Settings) appears at the top of the screen, centered, just below the notch. Moving the pointer does not bring it up or take it away. It stays until you press `⌃⌥⌘B` again, press **Esc**, click anywhere off the bar (on the video, say), or leave full screen. Neither that Esc nor that click is sent to the target. While a menu from the bar is open, such as the record button's, Esc and a click close the menu and the bar stays. If the pointer is captured in relative mode, bringing up the bar releases it, so the bar can be clicked.

![The full-screen controls bar below the notch](docs/images/full-screen-controls.png)

### Fit this Mac

The KVM's panel › Video › EDID starts with **Fit this Mac**: **Full screen** (the screen below the notch) and **Maximized window**, each with the size and refresh it will send. **Fit using** picks how they're sized:

- **Points** (default): no scaling needed on the target, 60 Hz.
- **Pixels – Sharp**: Retina detail, at up to 30 Hz. Needs about 200% display scaling on the target.
- **Pixels – Smooth**: the largest size that runs at 50 or 60 Hz (60 Hz when both give the same size). The KVM's capture falls behind on larger modes at these rates, so they're held to 241.5 MHz and an 88.8 kHz line rate, what GL.iNet's own 2560×1440 at 60 Hz preset uses. A 30 Hz mode may go up to 297 MHz.

Sizes are worked out for the window's screen, as multiples of 16, with a thin black border for what's left over. Choosing one makes the target re-detect its display. When you connect from a Mac whose screen differs from the one the KVM was fitted for, Overlook offers **Refit for this Mac**.

### View only

To watch a target without touching it, turn on **view only**: press `⇧⌘M`, choose **View › View Only**, or click the eye in the toolbar (between Connections and full screen). It is per window, and lit or checked while on, and the window title says **View only**.

- No key, click, scroll, paste, snippet, boot-key tap, Ctrl+Alt+Delete, wake packet or power button reaches the target. Turning it on releases anything held there and lets go of a captured pointer.
- Dragging on the video moves the window.
- Screenshots, recording, OCR selection and Copy Text from Area work as usual.
- Press `⇧⌘M` again, choose the menu item, or click the eye to send input again.
- Every new connection starts with input on. Reconnect keeps view only on.

### Clean view

To share only the target's screen in a video meeting, turn on **clean view**: press `⌃⌘C` or choose **View › Clean View**. The title bar, the traffic lights, the toolbar and the window's shadow go, and the window is the video and nothing else. Nothing is drawn over it.

![A window in clean view: only the target's screen](docs/images/clean-view.png)

- The video stays where it was on screen, and the stream does not reconnect.
- Drag the top few points of the window to move it. Everything below that goes to the target as usual. Drag an edge to resize; the video keeps its shape.
- The window is still listed by the KVM's name, so a meeting app's window picker finds it.
- Press `⌃⌘C` again or choose the menu item to leave. The window gets its old frame and chrome back; if you moved or resized it in clean view, the chrome comes back around the video where it is now.
- Clean view is not available in full screen, and entering full screen leaves it.

### Window size

**Window › Window Size** sizes the window to the video: **0.5×**, **0.75×**, **1× pixel for pixel**, **1.5×**, **2×** and **Fit to Screen**.

- Each item shows the size the video gets, in points; the title bar and toolbar go on top. The size the window has now is checked.
- 1× is pixel for pixel: one pixel of the target's screen to one pixel of this Mac's, so on a Retina display a 1920 × 1080 target is 960 × 540 points. The other multiples are of that.
- **Fit to Screen** is the largest size at the video's shape that fits the screen (without the menu bar and Dock).
- A size that does not fit the screen is greyed out, marked "won't fit".
- The window keeps its top-left corner, and moves only as far as it must to stay on screen.
- Dragging an edge keeps the video's shape. Filling the screen (dragging the window to the top of the screen), tiling or Zoom keeps the size macOS gives the window, and the video gets black bars at the sides or top and bottom.
- Not available until there is video, or in full screen. In clean view the sizes are of the whole window.

### Float on top

To keep a console window above your other apps' windows, say to watch a target boot while you work in another app, choose **Window › Float on Top**. It is checked while on.

- It is per window, and every new window starts with it off. It is not remembered when Overlook quits.
- The window title shows a pin after the dot, with **On top** after it when the title has nothing else to say. When it shows another note (**View only**, **Pointer captured · ⌃⌥ releases**, **Slow connection**, **Reconnecting…**), only the pin shows, before the note. Hold the pointer on the pin to see "On top".
- In full screen the window is not kept on top. Leaving full screen puts it back on top if Float on Top is still on.
- Clean view keeps it on top.
- No keyboard shortcut.

### When the target reboots

When the target stops sending a picture (a reboot, sleep, a cable pulled), Overlook keeps the session and shows **No Signal from Target**, and checks about once a second for the picture to come back.

To reach the BIOS or boot menu, click **Tap Del** on that popup (the arrow picks Del, F2, F10, F11, F12 or Esc), or use **Keyboard › Tap Boot Key**. Overlook taps the key four times a second for 15 seconds, with a countdown at the bottom of the video. Pressing any key, **Stop**, or **Keyboard › Stop Tapping** ends it early. The last key used is remembered per KVM.

### Send Ctrl+Alt+Delete

**Keyboard › Send Ctrl+Alt+Delete** sends Ctrl+Alt+Delete to the target, for a Windows sign-in screen, say: Left Control, Left Alt and Delete (the forward delete key) go down in that order, are held briefly, and come up in reverse order, in line with every other key. It is greyed out unless the window is connected, and while it is view only. It has no shortcut.

Under it, three more work the same way: **Send Alt+Tab** (Left Alt and Tab, once, so the target switches to the window it used last; pressing `⌥Tab` yourself while keys go to the target lets you keep tabbing), **Send Windows Key** (one tap of the left Windows key, which opens the Start menu on Windows) and **Send Caps Lock** (turns Caps Lock on or off on the target).

### The KVM's own shortcuts

A KVM keeps a list of shortcuts in its web page, under Toolbox › Shortcut (**Modify** edits it there). Overlook reads it when it connects. **Keyboard › *KVM*'s Shortcuts** lists them by name, and the KVM panel's **Input › Shortcuts** shows each with its keys; choosing one, in either place, sends its keys to the target the way Send Ctrl+Alt+Delete does: down in order, held briefly, up in reverse. The submenu appears only for a KVM that has shortcuts, and both are greyed out while view only.

### Snippets

A snippet is a piece of text with a name, kept on this Mac for every KVM: a user name, a command you type often, or the keys that get a target into its boot menu. **Keyboard › Type Snippet** lists them by name; choosing one types it into the target the way a paste is typed, and the window shows **Typing "name"** with a **Stop** button while it runs. Disconnecting or turning on view only stops it too. The snippets are greyed out while the window is disconnected or view only. They have no keyboard shortcuts. **Edit Snippets…**, at the bottom of the list, opens **Settings › Snippets**.

- The text is typed exactly as written: spaces at either end are kept (a paste trims them), and each line break is a Return.
- A **secret** snippet's text is kept in the keychain, not in Overlook's settings. The menu and the Settings list show only its name, with a lock; Settings shows its text as dots. The log never records any snippet's text.
- Snippets run one after another: a second one waits for the first to finish.
- With **Type slowly (for BIOS and boot screens)** on, the snippet's text is typed slowly, as **Paste Slowly to Target** types; its keys, combinations and pauses are sent as usual. A KVM set to **Always type slowly to this KVM** types every snippet slowly.

With **Interpret escape sequences** on, a snippet can also press keys and pause:

| Sequence | Sends |
|---|---|
| `\n` | Return |
| `\t` | Tab |
| `\\` | A backslash |
| `\e` | Escape |
| `\b` | Backspace |
| `\{F2}`, `\{Esc}`, `\{PageDown}` | That key: F1–F24, Esc, Return (or Enter), Tab, Backspace, Delete (or Del), Insert, Home, End, PageUp, PageDown, Up, Down, Left, Right, Space, PrintScreen, Pause, Menu, a letter or a digit |
| `\{Ctrl+Alt+Del}`, `\{Win+R}`, `\{Shift+F10}` | A combination: the modifiers go down in order, then the key, and all come up in reverse order |
| `\{wait 2s}`, `\{wait 0.5s}` | A pause, of at most 30 seconds |
| `\u{e9}` | The Unicode character with that hexadecimal code (é) |

- Modifiers can be written the Windows way or the Mac way, in any case: Ctrl, Control or ⌃; Alt, Option, Opt or ⌥; Shift or ⇧; Win, Cmd, Command, Meta, Super or ⌘. Win and ⌘ are the same key on the target.
- Any other backslash sequence, a key name Overlook doesn't know, or a `\{` without its `}` is an error. Settings says what is wrong and where, and the snippet keeps its last version that worked until it's fixed.
- Text goes through the KVM's text-entry API, as a paste does; keys and combinations go over the same connection as the keys you type. Each step finishes before the next one starts.

### Power

The **Power** menu acts on the key window's KVM and is greyed out while that window is disconnected. In [view only](#view-only) the wake and power items are greyed out too, since they reach the target; **Edit Wake List…** stays, as it changes only the KVM's list.

- **Wake <name>**: wakes the KVM's default machine in one click. Shown only when the KVM has one.
- **Wake Target**: the KVM's wake list by name, with each machine's MAC address after it. Choosing one has the KVM send it a Wake-on-LAN packet, and the window shows "Wake sent to <name>" for a few seconds. **Edit Wake List…** is at the bottom.
- **Power On**, **Shut Down**, **Force Off…** and **Reset…**: the target's power buttons, through the KVM's ATX board. Shown only when the KVM reports one (see [ATX power](#atx-power)).

#### Wake-on-LAN

The KVM sends the wake packet from its own network, so the machine only has to be on the KVM's LAN, not the Mac's. The wake list is kept on the KVM, the same list GL.iNet's web UI shows, and Overlook reads it when the window connects.

**Edit Wake List…** lists each machine's name, MAC address and IP address:

- **Remove** takes a machine off the KVM's list.
- **Default** marks the machine **Wake <name>** wakes. The default is kept on this Mac, one per saved KVM; clicking it again leaves the KVM with none.
- **Add** puts a machine on the list from a name, a MAC address (six pairs of hex digits, split by colons or dashes or not at all) and an optional IP address. A MAC already on the list renames that machine. Without a name the KVM names it `device-` and the MAC's last four digits.
- **Scan…** has the KVM look for machines on its network and lists what answers, with **Add** for each one not yet on the list.

#### ATX power

With GL.iNet's ATX board wired to the target's power and reset headers, the Power menu also has:

- **Power On**: presses the power button. Enabled only while the target is off.
- **Shut Down**: presses the power button, so the target's operating system shuts down as it would for that button. Enabled only while the target is on.
- **Force Off…**: holds the power button for 5 seconds. Enabled only while the target is on, and asks first: "Force off <KVM>'s target?"
- **Reset…**: presses the reset button. Enabled only while the target is on, and asks first: "Reset <KVM>'s target?" Both questions' buttons are marked destructive.

All four are greyed out while the KVM is pressing a button. Overlook reads the target's power from the KVM when the window connects and every 3 seconds while it stays connected, and the Connections panel shows it under the connection status: "Target power: ● on", with a green dot (gray and "off" while the target is off), and "· ● disk active" with an amber dot while the target's disk light is lit (GL.iNet's firmware, as published, always reports the disk light off). Without an ATX board the items and the line aren't shown.

### Notifications

Overlook sends a macOS notification, titled with the KVM's name, when one of these happens while you aren't looking at that KVM's window: Overlook isn't the app in front, another window is, or the KVM's window is minimized, hidden, on another desktop or covered.

- **The picture is back**: the target's picture came back after **No Signal from Target** (see [When the target reboots](#when-the-target-reboots)), if it was gone for 5 seconds or more. "The target's picture is back (No Signal for 1 min 12 s)."
- **Disconnected**: the connection dropped without you asking and Overlook is reconnecting ("Lost the connection to the KVM: Signaling went silent."), or Overlook stopped trying to reconnect. Disconnecting, closing the window and quitting send nothing, and neither does the reconnect as this Mac wakes from sleep.
- **Typing finished**: a paste of more than 2,000 characters, or a snippet, finished ("Finished typing 2,140 characters.", "Snippet “Sign in” finished.") or failed ("Typing stopped: …"). One you stop sends nothing.
- **Upload finished**: a file uploaded from the Files panel is on the KVM's storage ("Uploaded debian-13.iso to the KVM's storage."), or the upload failed and why. The same goes for a file the KVM downloads from a URL ("The KVM downloaded debian-13.iso to its storage.").

Click a notification to bring that KVM's window forward; if the window has closed since, Overlook comes forward instead. macOS asks whether Overlook may send notifications the first time it has one to send. Turn them off, all of them or one kind, in **Settings › General › Notifications**, or in **System Settings › Notifications › Overlook**.

### Sync between Macs

**Settings › General › Sync through iCloud Drive** keeps Overlook's setup the same on every Mac that turns it on. It is off until turned on, and can't be turned on while iCloud Drive is off for the Mac ("iCloud Drive isn't turned on for this Mac.").

What syncs:

- Saved KVMs: each one's nickname, addresses, last-used address, type and capabilities.
- Certificate pins, so a KVM's certificate is checked on the second Mac from its first connection there. A synced pin never replaces or removes one this Mac already has for an address a saved KVM uses: a KVM whose certificate changed and was trusted again on the other Mac shows the mismatch once on this one too.
- Snippets, in their order. A secret snippet syncs its name and its switches only: its text stays in the keychain of the Mac it was typed on, and is typed in again on each Mac.
- Each KVM's boot key, the machine **Power › Wake <name>** wakes, **Always type slowly to this KVM**, **Pressing ⌘ alone taps the Windows key**, each KVM's sound volume and mute, and the address pairs answered **Keep separate**.
- This Mac's settings: notifications, app appearance, waking the target's display, relative mouse sensitivity and unaccelerated input, trackpad scroll speed, macOS shortcuts to the target, the recording mode and codec, the region outline, Audio, Microphone and Play audio from, video and audio addresses, Show Stats, the Fit this Mac mode, Search for KVM's places to look, and the eject reminder's "Never show me this again".

What doesn't: passwords and sign-in tokens (sign in to each KVM once per Mac), a secret snippet's text, the connection log, screenshots and recordings, window sizes and places, and what belongs to one Mac: the microphone and output devices, the screenshot and recording folders, and the Fit this Mac entry last chosen for each KVM.

The file is `~/Library/Mobile Documents/com~apple~CloudDocs/Overlook/Overlook Sync.json` (iCloud Drive › Overlook in Finder). Overlook reads and writes it when the switch is turned on, at launch, when Overlook becomes the active app, a few seconds after a change to something that syncs, and when iCloud brings down another Mac's version (checked every minute too). Each KVM, pin, snippet and setting is merged on its own, the most recent change winning, so changes to different things on two Macs both stay; a deletion wins over an older change and is remembered for 90 days. A file written by a newer Overlook is left as it is ("This file was written by a newer Overlook."). **Last synced** says when, and the other Mac that last wrote the file.

**Export…** saves the same JSON for this Mac's data as it is now, anywhere you choose. **Import…** merges such a file (or the sync file itself) into this Mac's data the way a sync does, and says what it added or changed ("Imported 2 KVMs and 3 snippets."). Neither needs the switch on.

### Stream stats and the connection log

The window title is the KVM's name and a dot for the connection:

- **Green**: connected, and the video is live.
- **Amber**: the connection is slow. The title says **Slow connection**.
- **Red**: the video is connecting, or was lost and is reconnecting. The title says **Reconnecting…** once the video had been up.
- **Gray**: not connected. A window with no KVM chosen is titled **Overlook**, with no dot.

Otherwise the title says **View only** in [view only](#view-only), and in relative mouse mode **Click the video to capture the pointer** or **Pointer captured · ⌃⌥ releases**. In absolute mode it says nothing more. While the window [floats on top](#float-on-top), a pin follows the dot. Hold the pointer on the dot to see how you're connected and how long keys take: "Connected via LAN · keys 8 ms" (or Tailscale, or public). The Window menu, Mission Control and a meeting app's window picker list the window by the KVM's name alone.

The connection is slow when, for 5 seconds running, keys take over 150 ms to reach the KVM and be answered, the video arrives at under half the frame rate of the KVM's HDMI input, or over 2% of the video's packets are lost. It stops being slow once none of these has held for 5 seconds. While it is slow, an amber notice at the top of the video says why: "Slow connection: keys take 340 ms", "video at 12 of 30 fps" or "3% of video lost". While the video is lost a red one says "Connection lost", and "reconnecting (retry 2 of 4)" while Overlook retries. **Show log** in either opens the connection log. The menu-bar icon turns amber or red too, for the worst of the connected windows.

**View › Show Stats** shows three lines over the top-right corner of the video: `Keys 8 ms` (the keyboard and mouse link's round trip, the number that says whether typing will feel right), `Video 455 kbps · 30 fps`, and `Lost 0%` (video packets lost over the last 5 seconds). It is off at first, and on or off for every window on this Mac. The Connections panel adds the rest: resolution, jitter buffer and playout delay, decode time, packet counts and the ICE round trip.

Neither the notices nor the stats are drawn in clean view, or into screenshots and recordings.

<img src="docs/images/connections.png" alt="The Connections panel: the KVM, Scan and Manual Connect, and the connection's stream stats" width="400">

The connection log (the toolbar's log button) shows what each connection did, step by step. **This window** shows this window's connection and the app's own events; **All devices** shows every window's, each line tagged with its KVM. The same lines go to `~/Library/Logs/Overlook/connection.log`, where a connection's lines name the KVM after the category: `[ice] [192.168.0.131] …`.

<img src="docs/images/connection-log.png" alt="The connection log beside the video, listing one connection's steps" width="400">

---

## Keyboard shortcuts

`⌘C`, `⌘V` and every other key go to the target while keys are being sent there, so copy and paste work inside the target's own apps. Overlook keeps these few for itself:

| Shortcut | Does | Menu |
|---|---|---|
| `⇧⌘C` | Turns OCR selection on or off | Edit › Toggle OCR Selection |
| `⇧⌘V` | Pastes this Mac's clipboard to the target | Edit › Paste Clipboard to Target |
| `⌥⇧⌘V` | Pastes this Mac's clipboard to the target slowly, for BIOS and boot screens | Edit › Paste Slowly to Target |
| `⇧⌘S` | Saves a screenshot | Capture › Save Screenshot |
| `⇧⌘R` | Starts or stops a recording | Capture › Start Recording |
| `⇧⌘T` | Copies the text in an area you drag | Capture › Copy Text from Area |
| `⇧⌘M` | Turns view only on or off | View › View Only |
| `⌃⌘C` | Turns clean view on or off | View › Clean View |
| `⌃⌥⌘B` | Shows or hides the full-screen controls (full screen only) | View › Show Full-Screen Controls |
| `⌘Q` | Quits, releasing held keys and hanging up first | Overlook › Quit Overlook |
| `Esc` | Hides the full-screen controls bar, only while it's showing | — |
| `⌃⌥` | Releases a captured pointer in relative mode (press and let go) | — |

- **The target never gets these.** On a Windows target that means Win+Shift+C, Win+Shift+V, Alt+Win+Shift+V, Win+Shift+S (Snipping Tool), Win+Shift+R, Win+Shift+T, Win+Shift+M, Ctrl+Win+C, Ctrl+Alt+Win+B and Win+Q aren't reachable through Overlook. The `⇧`, `⌃` and `⌥` of these chords still reach the target, pressed and let go.
- **Exact modifiers only.** With an extra `⌥` or `⌃` (`⌃⇧⌘V`, `⌥⇧⌘C`), or a missing one (`⌘C`, `⌘B`), the keystroke goes to the target as usual. (`⌥⇧⌘V` is Paste Slowly's own.) Caps Lock and Fn don't count either way.
- **Once per press.** Holding the keys down doesn't repeat the action.
- **Your layout's letters.** The letters are the ones your keyboard layout types, as in any Mac menu: on Dvorak `⇧⌘C` is the key that types C, and on AZERTY `⌘Q` is the key that types Q. On "Dvorak – QWERTY ⌘" they're on the QWERTY keys; on a layout without Latin letters they follow the Latin layout you used last. Every other key reaches the target by its position, and the target applies its own layout.
- **With keyboard capture off**, the menu shortcuts still work, and `⌘C` and `⌘V` copy and paste in Overlook's own text fields.
- **`⌃⌥` and chords.** The pointer is released as you let go, so a chord that starts with `⌃⌥` (`⌃⌥⌘B`, or `⌃⌥←` for the target) doesn't release it.

### macOS shortcuts on the target

macOS acts on some shortcuts itself before any app sees them: `⌘Tab`, `⌘Space`, Mission Control (`⌃↑`, `⌃←`, `⌃→`) and the screenshot keys `⇧⌘3`, `⇧⌘4` and `⇧⌘5`, among others. To send those to the target as well, turn on **Keyboard › macOS Shortcuts Go to Target**, or **Settings › Input › Send macOS shortcuts to the target**; they're the same setting, off by default.

- It needs **Accessibility access**. The same section shows **Allowed**, or **Not allowed** with a button that asks macOS and opens **System Settings › Privacy & Security › Accessibility**, where Overlook's switch is. The status is checked again whenever a window comes forward.
- It works only while keys are going to the target: a console window is in front, connected, not view only, and no panel or drag overlay is up. Otherwise macOS keeps its shortcuts as usual.
- Overlook's own shortcuts (the table above) still stay with Overlook, and `⌃⌥` still releases a captured pointer.
- The power button, Touch ID and password fields (secure input) can't be caught.

### Menu bar menu

Overlook has no global shortcuts: nothing it does is triggered by keys pressed while another app is in front. The menu bar item's menu (right-click the item) has **Quick Connect**, **Scan for Devices**, **Enable OCR** and the rest; choose them with the mouse. The key equivalents shown next to them (`⌘K` Quick Connect, `⇧⌘D` Scan for Devices, `⌘O` Enable OCR) only work while that menu is open.

Earlier versions had `⇧⌘V` (Quick Connect), `⇧⌘O` (OCR) and `⇧⌘D` (scan) as global shortcuts. They were removed because they could not stop the keystroke reaching the app in front, so they fired alongside that app's own shortcuts.

---

## Settings

Settings are in two places:

- **Overlook › Settings…** (`⌘,`): this Mac's settings, the same for every window.
- **The KVM's panel** (the toolbar's gear): the KVM's own settings, read from and written to the KVM, aligned with GLKVM's web UI (`Overlook/WebUISettingsPanel.swift`).

### This Mac (Overlook › Settings…)

#### General

- App appearance.
- **Wake the target's display when connecting**: one Shift press after each connect. Off by default.
- **Notifications**: **Send notifications** (on by default) and, under it, one switch per event: the target's picture comes back after No Signal, a KVM disconnects while you're in another app or window, a long paste or snippet finishes, an upload or KVM download finishes or fails (all on), and a time-lapse finishes (off). The switches are greyed out while Send notifications is off. When macOS is blocking Overlook's notifications, a line says so, with **Open System Settings…**. See [Notifications](#notifications).
- **Sync between Macs**: **Sync through iCloud Drive** (off by default), with what syncs under it; **Last synced**; **Export…** and **Import…**. See [Sync between Macs](#sync-between-macs).

#### Audio

- Audio output toggle.
- **Play audio from**: the active window only (default) or all windows. Takes effect at once.
- Microphone toggle.

These, and the device choices below, are app-wide: every window's Settings shows and uses the same values.

**Important:** the UI indicates reconnect is required for audio/mic changes.

Playback and capture always go through Overlook's own CoreAudio device (`WebRTCAudioDevice`), bound to the chosen devices or, with **System Default**, to the defaults at connect time. A default that changes mid-session (AirPods connecting, headphones plugged in), or a chosen device that goes away, is followed by moving only the sound: the video and the keyboard and mouse stay connected.

#### Capture

- **Screenshots** / **Recordings** folders: where files are saved (`~/Pictures/Overlook`, `~/Movies/Overlook` by default). Click the path to open it.
- **Video codec**: H.264 (plays everywhere) or HEVC (smaller files). Applies to the next recording; audio is always AAC.
- What a recording keeps is chosen from the record button's menu (or Capture › Record): video and audio, video only, or audio only. A recording asked to include audio while Audio is off falls back to video only and says so.
- **Capture region**: the current region's size in target pixels with **Clear**, or **Select…** to draw one; **Outline the region on the video** hides or shows the dashed outline. The region is kept as a fraction of the target's screen, so a target that changes resolution keeps the same portion; crops are snapped to even pixel edges and are at least 16 × 16.

#### Input

- **Relative mode on this Mac** (see [Mouse](#mouse)):
  - **Local sensitivity** scales movement before it is sent. At 1.00× the target's cursor travels the same on-screen distance your local cursor would have, regardless of window size.
  - **Unaccelerated input (experimental)** sends raw pointer counts instead of macOS-accelerated movement, which avoids double acceleration when the target OS also accelerates the mouse. Turn off "Enhance pointer precision" (Windows) on the target for the most predictable result.
- **Scrolling**: **Trackpad scroll speed**, from 0.25× to 4× (1.00× by default), sets how far you scroll on a trackpad or Magic Mouse for each wheel step the target gets: at 1.00× one step per 10 points, at 2.00× one per 5. A mouse with a clicky wheel always sends one step per click. Applies at once in every window.
- **macOS shortcuts**: send `⌘Tab`, `⌘Space` and Mission Control to the target; needs Accessibility (see "macOS shortcuts on the target").
- The list of Overlook's shortcuts.

<img src="docs/images/settings-input.png" alt="Settings › Input: relative mode, the macOS shortcuts switch with Accessibility access allowed, and Overlook's shortcuts" width="400">

#### Snippets

- The list of snippets (see [Snippets](#snippets)), with **+** and **−** to add and remove one.
- For the selected snippet: **Name**, **Text** (a password field for a secret snippet), **Interpret escape sequences**, **Type slowly (for BIOS and boot screens)**, and **Secret (kept in the Keychain)**.
- With escape sequences on, **Insert escape sequence…** under the text lists keys, common combinations for Windows, Linux and Mac targets, **Other key or combination…** (press the keys and they're written for you), a pause, a backslash and **Unicode character…**. The sequence goes in where the cursor is.
- **Will send** shows what the snippet sends: text as it is, keys and combinations as small labels, pauses in orange, or what is wrong in red.
- Changes are saved as you make them.

#### Network

- **Video and audio addresses**: the chosen network only (default) or all addresses.

### The KVM (its panel)

These are read from the KVM and written back to it, so they stay with the KVM whichever Mac connects.

A change writes only what you changed; settings the web UI keeps for itself are left alone.

<img src="docs/images/kvm-panel.png" alt="The KVM's panel beside the video: Video, Remote device settings and Keyboard settings" width="400">

#### Video

- **Mode**: video processing mode (low-latency oriented).
- **Quality Presets**:
  - Low: `h264_bitrate=500`, `h264_gop=30`, `stream_quality=0`
  - Medium: `h264_bitrate=2000`, `h264_gop=30`, `stream_quality=1`
  - High: `h264_bitrate=5000`, `h264_gop=60`, `stream_quality=2`
  - Ultra-high: `h264_bitrate=8000`, `h264_gop=60`, `stream_quality=3`
  - Lossless: `h264_bitrate=20000`, `h264_gop=60`, `stream_quality=4`
  - Custom: unlocks the advanced streamer controls
  - When the device's current EDID is the 4K preset, every preset sends half the GOP (30 → 15, 60 → 30), as the GLKVM web UI does. The bitrate is unchanged.
  - A device whose stored `stream_quality` is the web UI's Auto (5) shows Custom; Overlook does not offer Auto.

- **EDID**:
  - Pick from known-good EDID presets.
  - Or a **Fit this Mac** entry (see [Fit this Mac](#fit-this-mac)).
  - Or choose "Custom" and paste your own EDID blob.

#### Mouse

- The KVM's mouse mode, the jiggler, mouse polling, sensitivity, scroll rate and direction.

The device's **Mouse mode** (Absolute / Relative) is read from the KVM on connect, whenever input capture resumes, and when the KVM reports a HID state change. In relative mode the window title says whether the pointer is captured; in absolute mode it says nothing about the mouse.

- **Absolute** (default): the target's cursor follows your local cursor's position over the video. This only works when the KVM's HDMI input is the target's *only* display — with an extended desktop, absolute coordinates span every display and the cursor lands off-screen.
- **Relative**: works like a VM console. **Click the video to capture the pointer** — the local cursor is hidden and frozen while movement, clicks and scrolling go to the target. **Press and let go of `⌃⌥` (Control+Option) to release.** The release happens as you let go, so a chord that starts with `⌃⌥` (`⌃⌥⌘B`, or `⌃⌥←` for the target) does not release the pointer. The pointer is also released when the window loses focus or an overlay opens.
  - **Local sensitivity** and **Unaccelerated input** for relative mode are this Mac's settings: see [Input](#input).

#### Keyboard

- The keymap Overlook's paste types with.

#### System

<img src="docs/images/kvm-firmware.png" alt="The KVM panel's System section showing Update available: V1.10.3 release1 with an Update button, and an orange dot on the gear button" width="400">

- **Color mode**: the KVM's web UI theme.
- **Firmware**: the version the KVM runs. Overlook asks the KVM on connect, and every 12 hours while connected, whether GL.iNet offers a newer release. When it does, an orange dot appears on the gear button and on Overlook's menu-bar icon, and the panel shows **Update available** with the release notes.
  - **Update…** downloads the release on the KVM, with progress and Cancel, then installs it, keeping the KVM's settings. The KVM restarts, which takes a few minutes, and the window reconnects when it is back. If it hasn't answered after 3 minutes, **Search for KVM** looks for it at another address (see [The KVM has a new address](#the-kvm-has-a-new-address)).
  - A download whose signature the KVM rejects is not installed. Don't unplug the KVM while it updates.
- **Timezone**: the KVM's timezone, from the list it offers, with its clock under it.

The web UI's **Language** is kept by your browser, not by the KVM, so it has no row here; Overlook follows macOS.

#### Network

- **Hostname**: the KVM's name on the network. Type a new one and click **Save**.
- **Ethernet**: **DHCP** or **Static IP**, with what the KVM uses now underneath. A KVM on Wi-Fi says **Not in use** here. Static IP opens fields for the address, netmask, gateway and two DNS servers (the second optional); **Apply…** asks first, as the KVM may move to another address. If the window was connected through the old address, the saved KVM takes the new one and the window reconnects there. After switching to DHCP the KVM may come back somewhere new: **Search for KVM…** finds it.
- **Wi-Fi** (models that have it): a switch turns joining networks on or off. The network the KVM joined has a checkmark, with the address that network gave it, the band and the signal. **Other networks** lists what the KVM can see, with a lock on secured ones and signal bars; click the refresh button to scan. Click a network to show its password field and **Join…**, which asks first, as the KVM may move to another address. If the window reaches the KVM another way (Ethernet, say), the saved KVM takes the new Wi-Fi address too; if it was connected through the old Wi-Fi address, it reconnects at the new one, or offers **Search for KVM…** when it can't tell where the KVM went. **Saved networks** lists the networks the KVM remembers, each with **Forget**. Turning Wi-Fi off, or forgetting the joined network, asks first when the window reaches the KVM over Wi-Fi.
- **Hotspot**: whether the KVM's own hotspot is on, and its name. Overlook shows it but doesn't change it, as turning a hotspot on opens another way into the KVM.

#### Advanced

- **Reset Input and Video**: restarts the KVM's keyboard and mouse and its video streamer. Its settings stay.
- **Reset KVM**: **Reset to Factory Settings…** erases the KVM's settings, network, password and certificate, and restarts it. You type the KVM's name to confirm. Overlook then disconnects and forgets its sign-in and certificate; set the KVM up again in its web page before connecting.

---

## Troubleshooting

### The KVM has a new address

A KVM can come back from a restart or a firmware update with a new address from your router. When the video has been lost for 30 seconds, the video's notice offers **Search for KVM…** next to **Reconnect**. It opens a panel of places to look, each a checkbox (remembered for next time), and a **Search** button:

- **Its other saved addresses**, such as its Tailscale name, which a new LAN lease doesn't change. These are checked first.
- **This Mac's networks**: Bonjour and the Ethernet and Wi-Fi networks, as Scan sweeps them.
- **Around its last address**: the 254 addresses around the one it was last reached at, when that's a LAN address outside this Mac's networks. The sweep goes over whatever route reached it before, such as a Tailscale subnet route or a VPN, since routers usually hand out the new lease from the same range.

Overlook looks for a KVM presenting the certificate it remembers for this one, and sends the others nothing but the start of a TLS connection. If it finds it, the saved KVM takes that address (with its saved password and certificate) and the window connects there. The old address stays in the KVM's list until you remove it with **Edit**. If it isn't found, the notice lists what was searched. A KVM on a network this Mac has no route to can't be found this way; a DHCP reservation on your router keeps the address from changing.

### Scan doesn't find my KVM

- Make sure your Mac is on the same network as the KVM. Scan sweeps only the Mac's own Ethernet and Wi-Fi networks, not a VPN.
- Some networks block Bonjour (mDNS); the sweep still finds KVMs on your own subnet.
- Use **Manual Connect…** with the KVM's host name or IP address.

### Video is blank or unstable

- Check that the KVM's own web UI shows video.
- Click **Reconnect**, or disconnect and connect again.
- Turn on **View › Show Stats** and watch the kbps and fps to see whether frames are arriving, and the [connection log](#stream-stats-and-the-connection-log) for what the connection did.
- If the error mentions **WebRTC (Native)**, set the KVM's video mode back to **WebRTC** in its web UI.

### "No Signal from Target"

The KVM is connected, but the target isn't sending a picture: it's off, asleep or rebooting, or its HDMI cable is loose. The session stays up and video comes back by itself. See [When the target reboots](#when-the-target-reboots).

### "Certificate Changed"

The KVM presented a different certificate from the one Overlook remembered for it, after a factory reset or a firmware update, say. Choose **Trust New Certificate** only if you know why it changed; otherwise choose **Cancel**. See [Security](#security).

If it changes while you're connected, the next reconnect (automatic or the **Reconnect** button) stops instead of retrying: Overlook disconnects, sends nothing more to the KVM, and asks the same question. **Trust New Certificate** connects again; **Cancel** leaves the window disconnected.

### Connecting over Tailscale fails

- Check that Tailscale is connected on this Mac.
- Connect by the KVM's MagicDNS name, its full `*.ts.net` name or its 100.x address.

### macOS shortcuts don't reach the target

- **Settings › Input** must show Accessibility access **Allowed**. After installing a new build, macOS may keep the old build's entry: remove Overlook from **System Settings › Privacy & Security › Accessibility** and add it again.
- They go to the target only while keys do: the window is in front, connected, not view only, and no panel is open.

### OCR doesn't find text

- Raise the stream quality (a higher bitrate helps OCR); High, Ultra-high or Lossless avoid heavy compression artifacts.
- Make the text larger on the target.

### In relative mode the cursor drifts, stalls or moves the wrong way

- Check that the window title says **Click the video to capture the pointer** or **Pointer captured**. If it says neither, Overlook has the KVM in absolute mode and hasn't picked up its setting yet: open the KVM's panel once, or disconnect and connect again.
- Click the video to capture the pointer; movement is forwarded only while it's captured.
- Turn off pointer acceleration on the target (Windows: "Enhance pointer precision"), then tune **Local sensitivity** in **Settings › Input**.

### Paste doesn't work

- Make sure the window is connected.
- Click into a text field on the target first.
- Characters the target's keymap has no key for (emoji, for example) are skipped.

### The keychain keeps asking for access

A build signed without a Team changes identity every time it's built, so the keychain asks again whether Overlook may read its saved tokens and passwords. Choose **Always Allow**, or set a Team; see [Install a build in /Applications](#install-a-build-in-applications).

---

## Security

- Device certificates are pinned on first use, like SSH host keys: the first certificate a device presents is recorded, and later connections must match it. If it changes (for example after a factory reset) Overlook refuses to connect until you accept the new certificate from the prompt or **Forget** the device. Certificates that pass normal system trust are accepted without pinning. Ports 80/8080 use plain HTTP and are not protected.
- Device auth tokens are stored in your login keychain (one item per device, service `com.rcawston.Overlook.kvm-auth-token`), not in preferences; tokens saved by earlier versions are moved there on first launch. Treat them like passwords. Ad-hoc signed development builds may prompt for keychain access after a rebuild — choose Always Allow.
- **Save password for this device** (offered wherever a password is entered) keeps the password in the keychain too (service `com.rcawston.Overlook.kvm-password`) and uses it to log back in when the device's token expires. A saved password the device rejects is deleted so you are prompted again. Forgetting a device removes its token, password and pinned certificate.
- An address added to a saved device is held to the device's pinned certificate. Removing an address deletes its token and saved password (unless another saved device has that address) and keeps its pin, so a different KVM answering there later is reported as a changed certificate.
- Overlook keeps nothing the KVM sends on disk (no URL cache, no cookies), and the connection log names public, Tailscale and IPv6 link-local addresses by kind rather than writing them out.

---

## Development

### Project structure

- `Overlook/OverlookApp.swift`, `Overlook/AppEnvironment.swift`
  - The app and its delegate, and the stores the app's objects use (their own, or scratch ones while the app hosts the tests).
- `Overlook/ContentView.swift`
  - Main app UI and full-screen experience, the window's own title (the KVM's name), the connection notice and the stats display over the video, and the window's connect, Reconnect and Search for KVM paths.
- `Overlook/ConsoleWindowState.swift`, `Overlook/PanelPresentation.swift`
  - The window a console is in (full screen, clean view, whether it can be seen), and which of the trailing panels is open.
- `Overlook/VideoSurfaceView.swift`
  - Hosts the video view.
  - Routes mouse/scroll events.
  - Implements OCR selection gestures.
  - The video's notice (Connecting, Connection Lost, No Signal) with Reconnect and the Search for KVM panel.
- `Overlook/VideoFrameView.swift`, `Overlook/VideoFrames.swift`
  - The Metal video view, which draws each decoder's NV12 buffer on the GPU as it is, with its crop, rotation and colour matrix; and what sits on a connection's video track: the drawer that hands it frames (and stops while the window can't be seen), the relay to the manager, and the frame meter.
- `Overlook/WebRTCManager.swift`
  - WebRTC peer connection + Janus signaling.
  - Receiver stats collection.
  - Optional audio/mic track.
- `Overlook/WebRTCFactoryBuilder.h`, `Overlook/WebRTCFactoryBuilder.m`, `Overlook/RTCAudioDeviceShim.h`, `Overlook/Overlook-Bridging-Header.h`
  - Builds the peer connection factory with Overlook's own audio device, from Objective-C.
- `Overlook/WebRTCAudioDevice.swift`, `Overlook/CoreAudioDevices.swift`
  - The CoreAudio device WebRTC plays and records through, and the Mac's audio devices.
- `Overlook/InputManager.swift`
  - Keyboard/mouse capture.
  - Local→remote paste (`⇧⌘V`, and `⌥⇧⌘V` slowly), queued through `RemotePaste.swift`.
  - HID transport via WebSocket to the device.
- `Overlook/RemotePaste.swift`
  - Splits a paste into parts the device's `hid/print` types one request at a time, and runs pastes one after another; whether one is typed slowly, and the KVMs set to always type slowly.
- `Overlook/Snippets.swift`, `Overlook/SnippetViews.swift`
  - Snippets: the escape-sequence parser, the runner that sends a snippet's steps in order, the keychain store for secret text, Settings › Snippets and the window's notice while one is typed. The list itself is `SnippetPreferences`, in `MacPreferences.swift`.
- `Overlook/TargetPower.swift`, `Overlook/PowerViews.swift`
  - The Power menu: the KVM's wake list, MAC addresses, the default machine kept per KVM, the target's ATX power state and actions, the menu, the Edit Wake List and Scan sheets, the Force Off and Reset questions, and the Connections panel's Target power line.
- `Overlook/OCRManager.swift` + `Overlook/OCRViews.swift`
  - Apple Vision OCR pipeline.
  - Text region overlay + "Recognized Text" sheet.
- `Overlook/GLKVMClient.swift`, `Overlook/JSONValue.swift`
  - Device HTTP APIs (streamer params, system config, EDID, HID print, firmware version, update and install, the storage and file transfers, etc.), and the JSON values kvmd replies with.
- `Overlook/ConsoleSession.swift`
  - Everything one console window drives: its connection, stream, input, OCR, capture and panels, and the one connect/disconnect path the window and the menu bar share.
- `Overlook/SessionRegistry.swift`
  - Every window's session, which one is active (the key window's, or the last one key), one window per device, and quitting.
- `Overlook/ConsoleWindow.swift`
  - A console window's root view and its hookup to the session and registry, including the question before closing a window that is recording.
- `Overlook/AudioPreferences.swift`
  - The audio settings every window shares, and which windows play their audio and which one sends the microphone (`AudioRoute`, `SessionAudioRouter`).
- `Overlook/WindowDelegateInterposer.swift`
  - The one stand-in in front of a console window's SwiftUI delegate, which the close handling and the aspect-ratio and fullscreen handling register with.
- `Overlook/InputFocusGate.swift`
  - Which keyboard and mouse events a session may send: only its own window's, only while that window is key.
- `Overlook/SessionConnection.swift`
  - A session's connection to one device: authentication, connect and disconnect.
- `Overlook/KVMDeviceManager.swift`
  - The device catalog shared by every session: discovery, saved devices, and the search for a device that moved to another address.
- `Overlook/ConnectionsPopoverView.swift`, `Overlook/ConnectSheets.swift`, `Overlook/StatusBarView.swift`
  - The Connections panel, the Manual Connect and password (and two-factor code) sheets, and the status line.
- `Overlook/MenuBarAgent.swift`
  - The menu bar item: its list of KVMs (Show, Connect or Disconnect, firmware updates, New Window), its menu and its icon.
- `Overlook/StatusMenuModel.swift`
  - What the menu bar menu lists about the windows (connected sessions, the active one, recording) and its action labels, kept current from the registry.
- `Overlook/ViewModes.swift`, `Overlook/CleanView.swift`
  - View only and clean view: the toggles, the menu items, and clean view's window changes and drag strip.
- `Overlook/WindowSizeMenu.swift`, `Overlook/FullScreenControls.swift`
  - Window › Window Size and Window › Float on Top, and the full-screen controls bar.
- `Overlook/FitThisMac.swift`, `Overlook/FitThisMacScreen.swift`, `Overlook/EDIDGenerator.swift`, `Overlook/EDIDCatalog.swift`, `Overlook/EDIDPicker.swift`, `Overlook/RefitOffer.swift`
  - Fit this Mac sizes for the window's screen, EDIDs built for them, the preset catalog, the picker, and the refit offer on connect.
- `Overlook/TargetSignal.swift`, `Overlook/BootKeyTapping.swift`, `Overlook/BootKeyViews.swift`
  - Telling a target with no picture from a broken stream, and tapping a boot key.
- `Overlook/Notifications.swift`
  - macOS notifications: what each event says, the settings behind Settings › General › Notifications, whether one is sent (only while the KVM's window isn't the one in use), asking macOS for permission, and bringing the KVM's window forward when one is clicked.
- `Overlook/SystemShortcutTap.swift`, `Overlook/ShortcutKeyLayout.swift`, `Overlook/ScrollAccumulator.swift`
  - The event tap that sends macOS shortcuts to the target, matching Overlook's chords by layout, and turning scroll events into wheel steps.
- `Overlook/JanusSignaling.swift`, `Overlook/MediaNetwork.swift`
  - Janus transactions and sends, and keeping video and audio on the chosen network.
- `Overlook/DeviceIdentity.swift`, `Overlook/DeviceViews.swift`, `Overlook/DiscoveryRules.swift`
  - Nicknames and addresses, the device menu and Edit sheet, and what Scan lists.
- `Overlook/DeviceTrustStore.swift`, `Overlook/KeychainTokenStore.swift`, `Overlook/DevicePasswordStore.swift`
  - Certificate pins, and tokens and passwords in the keychain.
- `Overlook/ConnectionLog.swift`, `Overlook/ConnectionLogPanel.swift`, `Overlook/ConnectionLogView.swift`, `Overlook/StreamTelemetry.swift`, `Overlook/StreamTelemetryViews.swift`
  - The connection log, its panel and its summary in the Connections panel, the stream stats and their labels, the slow-connection check, and the title drawn in the toolbar, the connection notice and View › Show Stats.
- `Overlook/KVMStorage.swift`, `Overlook/KVMFilesPanel.swift`
  - The Files panel: the KVM's storage as kvmd reports it, upload and download names, the session's transfers in line and the operations on the storage (`KVMFilesModel`), and the panel's views.
- `Overlook/WebUISettingsPanel.swift`, `Overlook/WebUISettingsPanelModel.swift`, `Overlook/WebUISettingsSections.swift`, `Overlook/WebUISettingsActions.swift`, `Overlook/QualityPreset.swift`
  - The KVM's panel: its chrome, the state that survives closing it, one view per section (the Firmware row and its update included), what loading and changing each setting does, and the web UI's quality presets.
- `Overlook/SettingsWindow.swift`, `Overlook/MacPreferences.swift`
  - Overlook › Settings… and the preferences behind it.
- `Overlook/SettingsSync.swift`
  - Sync between Macs: the sync file and its records, the merge, working out this Mac's changes, reading and applying each store's synced data, the file in iCloud Drive, and Export and Import.
- `Overlook/OCRSnippet.swift`
  - Copy Text from Area.
- `Overlook/MediaCaptureHub.swift`, `Overlook/SessionRecorder.swift`, `Overlook/CaptureManager.swift`, `Overlook/CaptureViews.swift`
  - Screenshots and recordings. `MediaCaptureHub` is where decoded frames (`WebRTCManager.renderFrame`) and playout PCM (`WebRTCAudioDevice`) are handed over, and holds `CaptureRegionGeometry` / `FrameCropper` (region → even-aligned pixel rect; per-frame NV12/BGRA plane copy into a pooled buffer); `SessionRecorder` muxes them with `AVAssetWriter`, cropping to the region it was started with; `CaptureManager` owns the UI state (including the session-only capture region), folders and file names; `CaptureViews` has the toolbar controls, the region selection overlay and outline, the Capture menu and the settings section. The drag itself lives in `VideoSurfaceView`, next to the OCR drag.
- `Overlook/Info.plist`, `Overlook/Overlook.entitlements`, `Overlook/Overlook-AdHoc.entitlements`, `Config/Signing.xcconfig`
  - The app's Info.plist (local network use, Bonjour services, ATS exceptions for Tailscale), its entitlements, and which entitlements a build gets (see below).

### Release builds and code signing

The embedded `WebRTC.framework` carries its publisher's code signature. The app is built with the
hardened runtime, whose library validation only accepts frameworks signed with the app's own
Team ID — so an archive signed without one (Xcode's "Sign to Run Locally" / ad-hoc, which is what
`DEVELOPMENT_TEAM = ""` gives you) used to die at launch with a dyld error ("mapping process and
mapped file (non-platform) have different Team IDs"). Xcode disables the hardened runtime for
ad-hoc *Debug* runs, which is why Build + Run never showed it.

With a Team ID (your own in `Config/Local.xcconfig`, or Developer ID in
`.github/workflows/release.yml`), Xcode re-signs the framework with the app's identity and library
validation passes, so those builds use `Overlook.entitlements`, which has no exception. Only an
ad-hoc build (no Team ID) gets `Overlook-AdHoc.entitlements`, which adds
`com.apple.security.cs.disable-library-validation`; `Config/Signing.xcconfig` picks the file from
`DEVELOPMENT_TEAM`. The exception lets any library load into the app, which can hold
Accessibility and microphone access, so it is kept to the builds that can't do without it.

---

## Changes from upstream

Fixes and improvements over [rcawston/Overlook](https://github.com/rcawston/Overlook), grouped by area, are listed in [CHANGES.md](./CHANGES.md).

---

## License

This project is licensed under the **GNU General Public License v3.0**.

See [`LICENSE.MD`](./LICENSE.MD).
