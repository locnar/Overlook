# Changes from upstream

Fixes and improvements in this fork over [rcawston/Overlook](https://github.com/rcawston/Overlook), grouped by area. Each line says what was wrong and, where it isn't obvious, what Overlook does now.

## Security

- **Certificate trust**: every device connection (HTTP API, HID WebSocket, Janus signaling) accepted any TLS certificate.
- **Token storage**: device auth tokens — full keyboard and mouse control — were kept in UserDefaults, readable by any process running as the user.
- **Auth errors**: any connection failure (timeout, refusal, 5xx) was reported as "Authentication failed" and prompted for a password; a wrong password surfaced as a generic connection error.
- **Password retention**: typed passwords stayed in view state after a connect sheet closed, and reappeared in the field next time.
- **Save password**: when the device still took the saved token, a connect skipped the sign-in, so a password typed with Save password on was silently not saved (Manual Connect to a device whose token was still good, for example). The password is now checked by signing in with it: saved when the device takes it, reported as wrong when it does not.
- **Tailscale install**: installTailscale() downloaded a binary over the network, chmod +x'd it in a temp directory and ran it. The installer, and the unused Tailscale manager it was part of, are gone.
- **Global key monitor**: the menu bar agent's global keyDown monitor was never stored or removed, so it received every keystroke system-wide for the life of the process. It is gone altogether now: the menu bar has no global shortcuts (see "Menu bar menu" under Keyboard shortcuts).
- **libwebrtc**: pinned to an early-2023 M109 build with memory-safety fixes outstanding. It is now stasel/WebRTC 154.
- **Library validation**: every build disabled hardened-runtime library validation, Developer ID releases included, so a library swapped into the app bundle would load with the app's Accessibility and microphone access. Only ad-hoc builds, which can't re-sign the WebRTC framework, keep the exception now.
- **Two-factor sign-in**: a KVM with two-factor sign-in on could not be signed in to, as it wants the authenticator's 6-digit code after the password. The password prompt now asks for the code when the KVM has it on.
- **New addresses**: an address added to a saved device got the device's token and saved password but not its pinned certificate, so the first connection there trusted whatever certificate it was shown. The new address now takes the device's pin, and a different certificate is reported as changed.
- **Removed addresses**: removing an address from a device kept its token and saved password, which went to whatever KVM answered there later once its certificate was accepted. They are now deleted, unless another saved device has that address; the pin is kept.
- **Certificate changed mid-session**: a reconnect that met a changed certificate retried until it gave up, never asking about the certificate, and a sign-in again that met one left the old session running while the window said Disconnected. The session now ends as Disconnect ends it and the window shows Certificate Changed (as upstream PR #34 does for its own Reconnect).
- **Replies on disk**: the API and signaling sessions could keep the KVM's replies, its settings and TURN credentials among them, in the app's on-disk URL cache, and cookies in its cookie store; a reply that failed to decode was written to the system log. Neither session caches or keeps cookies now, and an unreadable reply is logged by path, status and size only.
- **Addresses in the log**: the connection log wrote out public, Tailscale and IPv6 link-local addresses (which can carry a MAC address), and logs get attached to bug reports. They are now named by kind; LAN addresses are written as before.

## Signaling and connection

- **Disconnect during a connect**: a Disconnect (or another connect) while a connect was still telling the KVM a console was attached let the video start anyway, in a window that said Disconnected. The connect now ends there.
- **Keepalive timer mode**: Janus keepalives ran on .default, so an open menu, a window drag, or a scroll tracking loop stopped them long enough for the server to reap the session.
- **Keepalive failures**: send errors were swallowed ("next user action will reconnect"), so a dead session just sat there.
- **Janus notifications**: hangup, timeout, media, slowlink and error were dropped by an early janusType != "event" bail, so a server-side disconnect never carried a reason.
- **App Nap**: no activity assertion, so occluding the window widened every timer's coalescing window — including the keepalive's.
- **Sleep/wake**: sockets don't survive sleep and nothing noticed until a read failed, which a black-holed path can delay for minutes.
- **Network path changes**: a Wi-Fi/Ethernet switch or a Tailscale direct↔DERP transition looked like an unexplained drop.
- **STUN**: a public STUN server was queried even for LAN, link-local and Tailscale peers, adding a round trip to every connect and stalling where UDP/3478 is filtered outbound.
- **Janus transactions**: waitForJanusTransaction waited forever when the device never answered.
- **Stale listeners**: a signaling listener belonging to a torn-down socket could act on its successor's state.
- **URLSession leak**: the signaling session retains itself until invalidated and was leaked on every connect.
- **Superseded connects**: an attempt superseded by a newer connect tore down its successor from its own error path.
- **Janus waiter**: create and attach registered their waiter only after sending, so a fast answer on the LAN was missed and the connect timed out after 8 s.
- **Stale candidates**: a candidate gathered just before a reconnect could be trickled to the new connection's video handle.
- **Stale stats**: a stats tick that outlived its connection wrote the old peer's counters over the new one's: a kbps spike, and the old connection's numbers shown for the new one.
- **Signaling sends**: keepalives, candidates and the SDP answer went to the socket all at once with no deadline. They now go one at a time, each with a deadline, and a missed deadline reconnects.
- **Unknown senders**: a candidate or offer from a handle other than the current audio or video one was applied to the video peer. It is now dropped and logged.
- **Old video tracks**: the video view stayed attached to every earlier connection's video track, so late frames from it fed the next connection's freeze detection, frame rate and screenshots.
- **Media network**: on a LAN connect, video started on the LAN and the KVM moved it to Tailscale about half a second in: a brief freeze, and a 3–6 s outage if Tailscale dropped. Video and audio now stay on the network of the address connected through (Settings › Network › Video and audio addresses), and only the KVM's private-range LAN addresses are used.
- **STUN for Tailscale names**: a bare MagicDNS name such as `mdesktopkvm` or a `*.ts.net` name still queried Google's STUN server. They are now treated as directly reachable, like 100.x addresses.
- **WebRTC (Native) mode**: connecting to a KVM set to the WebRTC (Native) video mode failed with a generic signaling error. It now says which setting to change on the KVM.
- **Target reboots**: when the target lost its picture (a reboot, sleep), the stall looked like a broken stream and Overlook reconnected over and over. It now asks the KVM first; while the target sends no picture the session stays up with "No Signal from Target".
- **Late tracks**: a track from a torn-down connection was handled off the main thread and could change the new connection's audio and playout settings.

## Input and HID

- **Keys from the Keyboard menu**: only Ctrl+Alt+Delete could be sent from a menu. Alt+Tab, the Windows key and Caps Lock can be too, and so can the shortcuts set up in the KVM's own web page, which Overlook listed but couldn't send.
- **Command alone**: ⌘ pressed and let go on its own was dropped, so the target's Start menu couldn't be opened. It now taps the Windows key, unless turned off for that KVM (from jnzn's fork).
- **Relative mode**: the vertical delta was inverted.
- **Sub-pixel deltas**: fractional movement was rounded away, so slow movement never moved the remote cursor.
- **Cursor capture**: the local cursor was never captured in relative mode, so deltas stopped at the screen edge.
- **Mouse mode sync**: the mode was read once on connect from the WebUI config — a stored preference, not the gadget's live mode — and the toggle only wrote that config back; kvmd silently drops relative reports sent to a gadget in absolute mode.
- **Device event stream**: an unbounded buffer that was never drained.
- **HID ordering**: each key and mouse event was sent in its own task, so they raced and reached the device out of order.
- **HID socket recovery**: a dropped socket stayed dropped until the device was reconnected by hand.
- **HID socket after a device restart**: after a drop the HID socket was tried for a few seconds at most, then left until the next keystroke, which was lost; Reconnect rebuilt only the video. kvmd runs its video streamer only while a socket that asks for the stream is open, and this socket is that one, so after a longer kvmd or nginx restart Reconnect ended at "Video stream stalled". The socket now asks for the stream by name (`stream=1`) and is tried every 5 s for as long as the session is connected; every video reconnect opens it first if it has died; and Reconnect signs in again (with the saved password, or the password prompt) when kvmd has forgotten the session's token.
- **Stuck keys**: keys and buttons held when the socket closed stayed held on the target.
- **Device switching**: switching devices from the menu bar kept a live HID socket open to the previous device.
- **Quit**: quitting with a key or button held left it held on the target, and the video session lingered on the device until its keepalive expired.
- **`⌘Q`**: reached the target as Meta+Q while input was captured, leaving no keyboard way to quit.
- **HID send deadlines**: a frame the HID socket never took stalled all input behind it, and quit waited on it. Each frame now has a deadline, and a socket whose pongs stop coming back is closed and reconnected.
- **ISO, JIS and F18–F20 keys**: the extra ISO key, JIS Yen and Ro, and F18–F20 were dropped. On an ISO keyboard the key left of 1 and the key by left Shift are swapped back, so each reaches the target at its position.
- **Shortcuts on other layouts**: Overlook's chords were matched by key position, so on Dvorak or AZERTY `⇧⌘C`, `⇧⌘V` and `⌘Q` were on the wrong keys. They now follow the letters the layout types, as menu shortcuts do.
- **Exact-modifier shortcuts**: Overlook's chords fired whenever `⌘` was held, so `⌃⌘V`, `⌥⌘C` or `⇧⌘V` never reached the target.
- **Held chords**: holding `⌘V` pasted the clipboard again on every key repeat, and holding `⌘C` toggled copy mode on and off. Each chord now acts once per press.
- **Help key**: the Mac's Help key, where a PC keyboard has Insert, was sent as "Help", which the device drops. It is now sent as Insert.
- **Caps Lock and modifiers**: macOS reports Caps Lock once per toggle, so forwarding it as a press and a release made the target toggle on every other press; releasing one Shift while holding the other read as a press. Each toggle is now a full press, and left and right modifiers are tracked separately.
- **Input from other windows**: with two console windows, typing in one could reach both targets, and keys could reach a target from a sheet open over its window. Input now comes only from the window in front.
- **Keypad =**: sent as NumpadEqual, which kvmd drops. It is now sent as Equal.
- **Slow wheel notches**: one slow notch arrived as a fraction of a line and rounded to nothing. Every notch now scrolls.
- **Horizontal scrolling**: went to the target backwards; the Mac and USB disagree on which way is positive.
- **Natural Scrolling**: this Mac's Natural Scrolling was passed on, so a target with its own setting applied a second one. Overlook now sends the physical direction and the target applies its own preference.
- **Trackpad scrolling**: a trackpad's point deltas went out as wheel steps, so trackpad scrolling ran far too fast on the target. They are now gathered at 10 points per wheel step.
- **Trackpad scroll speed**: the 10 points per wheel step could not be changed, and suited some targets better than others. **Settings › Input › Trackpad scroll speed** sets it, from 0.25× to 4× in 0.25 steps (1× is 10 points per step, 2× is 5). A notched wheel still sends one step per click.
- **Shortcuts that stop sending keys**: such a shortcut was also passed on to its own menu item, which could undo it straight away.
- **macOS shortcuts**: `⌘Tab`, `⌘Space`, Mission Control and the screenshot keys were always acted on by macOS. They can now go to the target instead, with **Keyboard › macOS Shortcuts Go to Target** or **Settings › Input**.
- **Snippets**: text typed often, or a key sequence such as a boot menu's, had to go through the clipboard or be typed by hand each time. **Keyboard › Type Snippet** types named snippets kept on this Mac, untrimmed, with escape sequences for keys, combinations and pauses; a secret one's text is kept in the keychain. **Settings › Snippets** edits them, with a preview of what each sends.
- **Type slowly**: BIOS and boot screens that drop keys typed at full speed had no slower way to paste; kvmd's `slow=true` on its text-entry call was never sent. **Edit › Paste Slowly to Target** (`⌥⇧⌘V`, kept from the target like `⇧⌘V`) types the clipboard slowly, a snippet's **Type slowly (for BIOS and boot screens)** types its text slowly, and **Always type slowly to this KVM** in the Edit… sheet makes every paste and snippet to that KVM slow.
- **Unused input path**: keys, clicks, moves and scrolls had a second way out, over a WebRTC data channel the device never opens, which nothing ever selected. It is gone, with the data channel; all input goes over the HID socket.

## Audio

- **Microphone entitlement**: the hardened-runtime build carried no audio-input entitlement, so a Release build could never be granted the microphone.
- **Mic without audio**: the device only carries the mic on its audio session, so Microphone with Audio off negotiated a session with no audio m-line and the mic went nowhere.
- **Stereo**: the SDP answer omitted stereo=1, so the device's stereo audio was decoded as mono.
- **CoreAudio sample rate**: a chosen input/output was asked for 48 kHz regardless of its nominal rate, so a 44.1 kHz DAC or a 16 kHz Bluetooth headset failed to initialize.
- **CoreAudio playback**: the custom device played mono.
- **CoreAudio capture buffer**: the capture buffer was reused with a byte size that shrank to the first callback's frame count.
- **Audio toggles**: Audio and Microphone reset to off at every launch while the device choices persisted.
- **Handle collision**: video offered on the audio handle was also rendered, so the two sessions fought over the view.
- **Audio unit setup**: a playout or recording unit that failed setup stayed stored, so the next call reported success and audio never played or captured. A failed unit is now discarded and the next call sets it up again.
- **Recorded audio**: while recording, each audio buffer was copied and handed off from the real-time audio thread, where an allocation can cause a dropout. Buffers now go through a ring allocated up front.
- **Volume and mute**: there was no way to turn a KVM's sound down or mute it short of turning Audio off in Settings. The toolbar's speaker mutes, its arrow opens a volume slider, and both are kept per KVM; recordings keep full level.
- **Audio device change**: AirPods connecting, the default output moving or a chosen device going away reconnected the whole session, so the video and keyboard dropped for a moment. Only the audio units move now (from jnzn's fork).

## Power

- **Wake-on-LAN**: the KVM's wake list could be used only from its web UI. The new **Power** menu lists it under **Wake Target** and has the KVM wake the machine chosen, with "Wake sent to <name>" in the window. **Edit Wake List…** adds (by hand or from the KVM's scan of its network) and removes machines on the KVM's own list, and marks one as the KVM's default, which **Power › Wake <name>** wakes in one click. Shortcuts has **Wake Target** too.
- **ATX power**: the client had the ATX calls, but nothing used them, so the target's power buttons could be pressed only from the KVM's web UI. With an ATX board, the Power menu has **Power On**, **Shut Down**, **Force Off…** and **Reset…**, each enabled only in the power state it fits and not while the KVM is busy, the last two after a question. Wake and the power items are greyed out in view only. The Connections panel shows "Target power: ● on", and "● disk active" while the disk light is lit, read every 3 seconds while connected.

## Device settings

- **Settings writes**: the device replaces its whole settings file on each write, and Overlook sent only the keys it knows, so every change erased the keys the device's web UI keeps for itself. A change now reads the device's settings first and writes them back with only its own keys changed.
- **Long paste**: `⌘V` text was cut at 1,024 characters by the device, and a long paste timed out partway through typing.
- **Large paste**: pasting a large clipboard by mistake started typing it at once, with no way to stop but disconnecting. Past 2,000 characters Overlook now asks first, with how long the typing will take, and a paste shows its progress with a **Stop** button.
- **Refusals**: a kvmd reply of `ok: false` with HTTP 200 was read as success, so a refused write (setting the EDID, say) looked like it worked. It is now reported as a refusal with the device's message.
- **Streamer limits**: a device whose streamer limits leave out an H.264 field failed to decode its whole streamer state, so a stall reconnected instead of showing No Signal. Each limit is now optional.
- **System and network settings**: the KVM panel's Language, Timezone and Network rows said "Not implemented yet". Timezone now sets the KVM's timezone and shows its clock; Network sets the hostname and Ethernet (DHCP or a static address, moving the saved KVM and the window to a new static address) and shows Wi-Fi status with the KVM's address, band and signal. Language is gone: the web UI keeps it in the browser, not on the KVM.
- **Wi-Fi setup**: the KVM panel only showed the KVM's Wi-Fi status, so joining or leaving a network meant its web UI. Network › Wi-Fi now turns Wi-Fi on and off, scans for networks, joins one with its password, and forgets saved ones, using the calls in kvmd's `api/repeater.py`. A join asks first and follows the KVM to its new address as an Ethernet change does, or offers Search for KVM. The hotspot's row shows its state only.
- **Reset KVM**: the panel's Reset KVM restarted only the KVM's HID and video streamer, where the web UI's Reset KVM is a factory reset. That button is now **Reset Input and Video**, and **Reset to Factory Settings…**, confirmed by typing the KVM's name, does the factory reset and forgets the KVM's sign-in and certificate.
- **Firmware updates**: the KVM's firmware could be updated only from its web UI. The KVM panel now shows the installed version and, when GL.iNet offers a newer release, its release notes and **Update…**, which downloads and installs it as the web UI does, waits for the restart and reconnects. An orange dot on the gear button and on the menu bar icon says an update is on offer.
- **Files on the KVM**: the client had the storage calls, but nothing used them, so the KVM's storage could be reached only from its web UI. The new Files panel uploads and downloads files with progress, deletes them, mounts a disk image on the target as a CD/DVD or USB stick, shares the storage with the target as a USB drive, and erases it. It offers to turn on the USB function each needs when the KVM has it off.
- **Drop on the video**: files could be uploaded only from the Files panel. Dropping files on a connected window's video now uploads them the same way, with an **Upload and mount** area for disk images that mounts the image once it's up.
- **Download from URL**: the client's `write_remote` call read the KVM's reply only once the download had finished, on the session that gives up after 30 seconds, so it had no progress, no way to stop and no chance with a large file; nothing used it. The Files panel's **Download from URL…** now has the KVM download a file from the web into its storage, with progress read from the KVM's streamed replies, Stop (the partial file is deleted), the KVM's reason when it fails, and an option to mount the image when it's done.
- **Mouse jiggler**: the toggle only wrote the web UI's record of its own switch, so the device's jiggler never started or stopped. It now drives the jiggler and shows what the device reports.
- **Mouse jiggler on newer firmware**: newer GL.iNet firmware is reported to switch the jiggler with `hid/set_jiggler_config`, which the public kvmd source does not have. Overlook tries it first, falls back to `hid/set_params` when the device answers 404 or 405, and remembers which one the device took for the rest of the connection.
- **Quality presets**: Overlook's presets didn't match the web UI's (Insane instead of Lossless, and different values), and a missing or unreadable quality showed as Medium. They now match, an unknown quality shows Custom, and on the 4K EDID every preset halves the GOP as the web UI does.
- **EDID labels**: the picker's names didn't match the EDID data: "Samsung" 1920×1200 is Epson, and refresh rates were rounded (59.95 shown as 60). Labels are now read from each EDID, and GL.iNet's own presets are named GLKVM.
- **EDID data**: the 2560×1664 AOC entry was missing a byte, so the device received it shifted by one from the serial number on.

## Devices and discovery

- **Nicknames and addresses**: a saved device can have a nickname, shown wherever the device is named, and several addresses (a LAN address and a Tailscale name, for example). **Connect** uses the last address used; its **Connect via** menu picks a specific one. A connect tries only that one address.
- **192.168.200.x**: Scan always swept 192.168.200.x (the GLKVM's setup network) and listed anything answering on .1 or .5 as a GLKVM. It is now swept only when the Mac is on that network.
- **Interfaces swept**: Scan swept VM bridges and Internet Sharing networks, and guessed at common subnets when it found none. It now sweeps only the Mac's own Ethernet and Wi-Fi (en*) networks.
- **Local Network**: the app did not declare its local network use or the Bonjour services it browses, which macOS 15 requires.
- **Duplicate results**: one KVM could be listed several times after a scan (two Bonjour services, a sweep hit, ports 443 and 80). Each host is now listed once.
- **Tailscale addresses**: a connect by a Tailscale address (100.x) or a full `*.ts.net` name failed with NSURLErrorDomain -1200: App Transport Security refused the device's self-signed certificate before Overlook's own check was asked. The Info.plist now names Tailscale's address ranges and `ts.net` as ATS exceptions, and the certificate pin (see Certificate trust) is the check there, as on the LAN.
- **Scan results**: Scan listed any host answering on the swept ports, such as a router or a NAS, and anything advertising a KVM Bonjour service. A host is now listed only when it answers as kvmd, and a sweep takes about 10 s instead of about a minute.
- **A KVM at a new address**: a KVM that came back from a restart or firmware update with a new DHCP lease could only be found with Scan and added again by hand, its password asked for again. **Search for KVM…**, offered when the video has been lost for 30 seconds and during a firmware update's wait, finds it by its pinned certificate in the places ticked (its other saved addresses, this Mac's networks, and the range around its last address, over any route), moves the saved device there with its token, password and pin, and connects.
- **Linking an open device**: **Add address** on a device already open in another window left two windows connected to one device. That window now comes forward and the linking window disconnects.
- **Links and Shortcuts**: nothing outside Overlook could connect it to a KVM. An `overlook://connect?device=<nickname>&via=<address>` link now connects to a saved KVM (by nickname or a saved address, through `via` or the address used last) without asking, in a new window or the KVM's open one; an unknown KVM or address says "No saved KVM named …". The Edit sheet shows each saved KVM's link with **Copy Link**. Shortcuts has **Connect to KVM**, **Disconnect KVM** and **Take Screenshot of KVM**, with Siri phrases such as "Connect to Linux KVM in Overlook".

## Sync between Macs

- **Sync between Macs**: a second Mac had to be set up by hand: every KVM saved again, every snippet typed again, every setting chosen again. **Settings › General › Sync through iCloud Drive** keeps saved KVMs, certificate pins, snippets, per-KVM choices and this Mac's settings the same on every Mac through one file in iCloud Drive, merged record by record; passwords, tokens and secret snippets' text stay in each Mac's keychain. **Export…** and **Import…** move the same data by hand.

## Telemetry and UI

- **Latency**: the Connections panel pinged over a WebRTC data channel nothing on the device answers, so it read 0 forever.
- **ICE RTT**: the selected candidate pair was found by a selected flag libwebrtc never sets, so ICE RTT was always blank.
- **Stats re-render**: ~15 scalar stats published several times per second re-evaluated the whole view hierarchy and leaked SwiftUI observation state — 101% CPU, footprint climbing past 450 MB.
- **Status menu**: items auto-enabled, so Disconnect's isEnabled never took effect; the connection sink also read the connected device back from the manager before `@Published` had updated it, so the status line was one step stale.
- **Connect sheets**: Return did nothing in the Manual Connect and Password sheets.
- **Release builds**: hardened-runtime library validation rejected the vendor-signed WebRTC.framework, so any Release build signed without a Team ID died at launch with a dyld Team ID mismatch.
- **Scan cancellation**: a scan could not be cancelled, and results from an abandoned scan still landed in the device list.
- **Scan probes**: 64 concurrent probes tripped router rate limiting and starved the mDNS browsers; each dead address cost up to six HTTP timeouts.
- **Scan progress**: the progress value was a timer that crept to 90% whatever the scan was doing, and the panel showed only a spinner. The panel now shows a bar driven by the scan itself, the network being checked with its addresses done and total, what the scan is doing (connecting to each address, checking the ports that answered, waiting for Bonjour) with the number found so far, and each KVM as it is found, marked Saved or New.
- **OCR busy state**: an OCR that found no text left the busy state set.
- **Empty OCR result**: a drag over an area with no text opened an empty Recognized Text sheet. It now shows a "No text found" notice instead.
- **Disconnected title**: a disconnected window was titled "Overlook - Overlook / Disconnected". It now names the device chosen in that window ("mdesktop - Disconnected"), or is just "Overlook" when none is.
- **Title while video is down**: the title said "Connected" while the video said "Connection Lost". It now says "Connecting…" or "Connection Lost" as the video does, and is shorter: "mdesktop - Connected / 3 ms RTT / …".
- **Unused code**: removed `HardwareControlManager` and `ContentControlBar`, which nothing used.
- **Reading order**: Copy Text from Area copied pieces of text in the order Vision found them, splitting lines at wide gaps. Text is now copied top to bottom, left to right, one line per screen line.
- **Capture menu**: Save Screenshot and Start Recording were enabled without video, then showed a "No video" notice. They are now greyed out until the window's video is showing.
- **Quick screenshots**: two screenshots in the same second got the same name, and the second overwrote the first. The second is now saved as "(2)".
- **Time-lapse**: there was no way to follow a long install or a reboot without watching it. **Time-lapse…**, in the record button's menu and the Capture menu, takes a picture of the target's screen every 1 to 3600 seconds and saves them as a video (H.264 or HEVC, at a chosen speed) or as numbered PNGs in a folder. It stops when you click its "42 · 7:00" label, after 15 minutes, 1 hour or 4 hours, or when the picture comes back after No Signal, and can skip pictures where nothing changed. A disconnect, closing the window or quitting saves what was taken.
- **OCR hang**: detecting text could leave its caller waiting forever if the OCR manager went away mid-call.
- **Video drawing**: the video view redrew the last frame at the display's refresh rate, copying the whole frame to the GPU each time, on a still screen too, and converted every decoded frame to I420 on the CPU first. It now draws once per new frame, and not at all while the window can't be seen (minimized, on another desktop, or covered). A Metal view of Overlook's own reads the decoder's NV12 buffer on the GPU as it is, with no conversion or copy on the CPU.
- **Video colour**: the old view read every frame as full-range BT.601, so the KVM's video-range picture had greyish blacks and slightly off colours. Frames are now converted with the matrix and range the decoder tags them with (BT.709 for HD when untagged).
- **OCR work**: OCR mode published a copy of the frame up to 12 times a second, recomputing the window's views each time; it ran a Vision pass every 650 ms on an unchanged screen; and every crop made a new Core Image context. The frame is now read when OCR runs, an unchanged screen reuses the last pass, and one context does every crop.
- **Timers**: the once-a-second stats and health timers had no tolerance, so macOS could not group their wake-ups with other work; the recording clock published twice a second for a label in whole seconds.
- **Menu bar list**: with two KVMs connected, only the active window's KVM showed **Disconnect**; the other offered **Connect**. Each connected KVM now shows **Disconnect**, which acts on its own window, and **Show** to bring that window forward. **New Window** replaces Scan, and the trash buttons are gone (forget a KVM in the Connections panel).
- **Connect from the menu bar**: the window opened for the connect also opened its Connections panel over it.
- **Wrong password from the menu bar**: a password typed in Quick Connect or the menu bar's password prompt, or a two-factor code, that the KVM turned down ended in a "Failed to connect" alert, and the connect had to be started again. The password prompt now opens again, says the password (or the password or code) was not accepted, and keeps the Save password choice.
- **Filling the screen**: dragging the window to the top of the screen (macOS's Fill) was held to the video's shape, so the window kept the full width and took the height that went with it, taller than the screen; the bottom of the target's screen, its taskbar included, ran off the bottom. It happened some of the time, depending on how macOS resized the window. Only dragging an edge is held to the video's shape now: a filled window keeps the screen's size with black bars at the sides, and the window never takes a shape taller or wider than the screen.
- **Float on Top**: a console window could not be kept above other apps' windows. **Window › Float on Top** keeps it there, per window and off in each new one; full screen sets it aside until the window leaves full screen. The title shows a pin while the window floats, with "On top" when there is no other note.
- **Window title**: the title was a line of live numbers and modes ("mdesktop - Connected / 8 ms RTT / 455 kbps / 30 fps dynamic / Mouse: Relative (captured)"), hard to read and changing every second. It is now the KVM's name, a green, amber, red or gray dot for the connection, and a short note only when there is one: View only, whether the pointer is captured in relative mode, Slow connection or Reconnecting…. The dot's tooltip says how the window is connected and how long keys take. The window's own title, which the Window menu and meeting apps list, is the KVM's name alone.
- **Slow connection**: nothing said when the connection was slow; the numbers in the title had to be read. Keys over 150 ms, video under half the HDMI input's frame rate, or over 2% of video packets lost, for 5 seconds, now show an amber notice at the top of the video saying which, with Show log. A lost video shows a red one, with the retry while Overlook reconnects. The menu-bar icon turns amber or red with them.
- **Notifications**: Overlook sent no notifications, so a KVM dropping, a target's picture coming back after a reboot, or a long paste or upload finishing went unseen while another app or window was in front. It now sends a macOS notification for each, only while that KVM's window isn't the one in use; clicking one brings the window forward. **Settings › General › Notifications** turns them off, all at once or one kind at a time.
- **Show Stats**: **View › Show Stats** shows the keys' round trip, the video's kbps and fps, and the packets lost, over the top-right corner of the video. Off at first, and remembered on this Mac.
- **Screen thumbnails**: nothing showed which connected KVM was which in the menu bar. The menu-bar popover now shows a small picture of each connected KVM's screen on its row, taken from its video every 5 seconds. Pictures are kept in memory only.
