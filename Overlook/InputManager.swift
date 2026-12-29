import Foundation
import Cocoa
import CoreGraphics
import Combine
import SwiftUI
import Carbon.HIToolbox
import ApplicationServices

@MainActor
class InputManager: ObservableObject {
    /// The app's own chords that keyboard capture keeps rather than sends: ⇧⌘S, ⇧⌘R, ⇧⌘C for
    /// OCR copy mode, ⇧⌘T for copying the text in an area of the screen, ⌃⌥⌘B for the
    /// full-screen controls, ⇧⌘M for view only and ⌃⌘C for clean view. Capture swallows every
    /// key before the menus can see it, so it reproduces them itself.
    enum LocalShortcut: Equatable {
        case saveScreenshot
        case toggleRecording
        case toggleCopyMode
        case copyTextFromArea
        case toggleFullScreenControls
        case toggleViewOnly
        case toggleCleanView
    }

    /// Where those chords go: this input manager's own session (`ConsoleSession` sets it), never
    /// another window's.
    var onLocalShortcut: ((LocalShortcut) -> Void)?

    /// The chords keyboard capture keeps for Overlook instead of sending them to the target, by
    /// letter (see `interceptedChord`):
    /// - ⇧⌘C toggles OCR copy mode;
    /// - ⇧⌘V types the Mac's clipboard on the target, and ⌥⇧⌘V types it slowly (`slow=true`);
    /// - ⇧⌘S saves a screenshot and ⇧⌘R starts or stops a recording.
    /// - ⇧⌘T copies the text in an area of the screen (the OCR snippet).
    /// - ⌃⌥⌘B shows or hides the full-screen controls (it does nothing outside full screen, but
    ///   is kept from the target there too, like the others).
    /// - ⇧⌘M turns view only on. While it is on keys no longer go to the target, so the View
    ///   menu's own ⇧⌘M is the one that turns it off.
    /// - ⌃⌘C turns clean view on or off.
    /// - ⌘Q quits Overlook, as in every other Mac app.
    ///
    /// All but ⌘Q are also menu shortcuts (Edit, Capture and View), reproduced here because capture
    /// swallows every key event before the menus see it. Plain ⌘C and ⌘V are the target's, like
    /// any other ⌘ keystroke, so copy and paste work inside the target's own apps.
    enum InterceptedChord: Equatable, CaseIterable {
        case copyMode
        case paste
        case pasteSlowly
        case saveScreenshot
        case toggleRecording
        case copyTextFromArea
        case toggleFullScreenControls
        case toggleViewOnly
        case toggleCleanView
        case quit

        /// The letter the chord is on, matched against what the key types on the current layout
        /// with ⌘ held, as macOS matches menu key equivalents.
        var letter: Character {
            switch self {
            case .copyMode: return "c"
            case .paste, .pasteSlowly: return "v"
            case .saveScreenshot: return "s"
            case .toggleRecording: return "r"
            case .copyTextFromArea: return "t"
            case .toggleFullScreenControls: return "b"
            case .toggleViewOnly: return "m"
            case .toggleCleanView: return "c"
            case .quit: return "q"
            }
        }

        /// Where that letter is on a U.S. keyboard (`NSEvent.keyCode`), used only when no keyboard
        /// layout can be read.
        var keyCode: UInt16 {
            switch self {
            case .copyMode: return 8
            case .paste, .pasteSlowly: return 9
            case .saveScreenshot: return 1
            case .toggleRecording: return 15
            case .copyTextFromArea: return 17
            case .toggleFullScreenControls: return 11
            case .toggleViewOnly: return 46
            case .toggleCleanView: return 8
            case .quit: return 12
            }
        }

        /// The exact modifiers the chord needs; any other of ⌘ ⇧ ⌥ ⌃ held as well makes the
        /// keystroke the target's.
        var modifiers: NSEvent.ModifierFlags {
            switch self {
            case .quit: return [.command]
            case .copyMode, .paste, .saveScreenshot, .toggleRecording, .copyTextFromArea, .toggleViewOnly: return [.command, .shift]
            case .pasteSlowly: return [.option, .shift, .command]
            case .toggleFullScreenControls: return [.control, .option, .command]
            case .toggleCleanView: return [.control, .command]
            }
        }
    }

    /// The modifiers a chord is matched on. Caps Lock, Fn and the keypad flag are left out, so
    /// they never keep a chord from being Overlook's.
    nonisolated static let chordModifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

    /// Which of Overlook's chords a key-down is, or nil when it goes to the target. A chord needs
    /// exactly its own modifiers among ⌘ ⇧ ⌥ ⌃: ⌘C, ⌘V, ⌃⇧⌘V or ⌥⇧⌘C, for example, are the target's.
    /// Its key is the one that types the chord's letter (`ShortcutKey.resolve`): on Dvorak, ⇧⌘C is
    /// the key labelled I, and the key labelled C (which types J) goes to the target.
    nonisolated static func interceptedChord(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, key: ShortcutKey) -> InterceptedChord? {
        let held = modifiers.intersection(chordModifiers)
        return InterceptedChord.allCases.first { chord in
            guard chord.modifiers == held else { return false }
            switch key {
            case .typed(let character): return character == chord.letter
            case .position: return chord.keyCode == keyCode
            }
        }
    }

    /// The same, reading what the key types from `layouts`.
    static func interceptedChord(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, layouts: ShortcutLayoutSource) -> InterceptedChord? {
        // Without exactly one chord's modifiers held nothing is a chord, so the layout is not read.
        let held = modifiers.intersection(chordModifiers)
        guard InterceptedChord.allCases.contains(where: { $0.modifiers == held }) else { return nil }
        let key = ShortcutKey.resolve(keyCode: keyCode, layouts: layouts)
        return interceptedChord(keyCode: keyCode, modifiers: modifiers, key: key)
    }

    /// Where the chords' letters are read: the Mac's keyboard layouts. Only the tests replace it,
    /// with layouts of their own, so nothing depends on the layout the Mac is using.
    var shortcutLayouts: ShortcutLayoutSource = SystemShortcutLayouts()

    /// What one input event became on its way to the target, before the transport.
    enum SentInput: Equatable {
        case key(UInt16, isDown: Bool)
        case button(MouseButton, isDown: Bool)
        /// In the target's direction: positive X pans right, positive Y scrolls up.
        case scroll(deltaX: CGFloat, deltaY: CGFloat)
        /// A key by kvmd's own name, as a KVM's shortcut lists it (`sendKVMShortcut`).
        case namedKey(String, isDown: Bool)
    }

    /// Sees every key, button and scroll event this manager decides to send. Only the tests set
    /// it: with no device attached, it is the one place a send can be observed.
    var sentInputObserver: ((SentInput) -> Void)?

    /// Asked about a plain Escape pressed while keys are being sent to the target, before it is
    /// sent: true when Overlook used it (the full-screen controls were up, and are now down), and
    /// then the target never sees that press. The session sets it.
    var onEscape: (() -> Bool)?

    /// Asked about a mouse press on the video before it is used: true when Overlook used it (the
    /// full-screen controls were up, and are now down). Then neither the press nor its release
    /// reaches the target, and in relative mode it does not capture the pointer. The session sets
    /// it. The controls bar's own click catcher normally takes such a click before the video sees
    /// it; this is for one that reaches the video all the same.
    var onVideoMouseDown: (() -> Bool)?
    /// Buttons whose press `onVideoMouseDown` took: their release is kept too.
    private var suppressedButtons: Set<MouseButton> = []

    /// Sees every ⌃⌥ press-and-let-go that releases a captured pointer, whether or not one is
    /// captured. Only the tests set it.
    var pointerReleaseChordObserver: (() -> Void)?

    /// Where ⇧⌘V reads the Mac's clipboard, and what ⌘Q does. Only the tests replace them, so a
    /// chord can be driven without touching the real pasteboard or quitting the test host.
    var readClipboardText: () -> String? = { NSPasteboard.general.string(forType: .string) }
    var terminateApp: () -> Void = { NSApp.terminate(nil) }

    /// Whether this session's window is key, and which presses it took; see `InputFocusGate`.
    /// Every keyboard and mouse path checks it before anything goes to the target.
    private(set) var focusGate = InputFocusGate()
    /// The session's own window. Pointer lock is tied to it, never to whatever `NSApp.keyWindow`
    /// happens to be.
    private weak var window: NSWindow?
    private var windowObservers: [NSObjectProtocol] = []

    private var webRTCManager: WebRTCManager?
    private var glkvmClient: GLKVMClient?
    private var glkvmWebSocketClient: GLKVMClient.WebSocketClient?
    private var keyEventMonitor: Any?
    private var mouseEventMonitor: Any?
    private var isCapturing = false
    private var mouseModeRefreshTask: Task<Void, Never>?

    // HID transport: every send is chained on `hidCommandTail` so key and mouse events reach the
    // device in the order they happened; a failed send schedules a socket reconnect.
    private var hidCommandTail: Task<Void, Never>?
    /// ⇧⌘V pastes, typed one at a time through the device's `hid/print`.
    private let remotePaste = RemotePasteQueue()
    /// The saved KVMs set to always type slowly, on this Mac; the Edit… sheet sets them.
    let slowTypingPreferences: SlowTypingPreferences
    /// The saved KVMs where ⌘ pressed alone sends nothing; the Edit… sheet sets them.
    let commandTapPreferences: CommandTapPreferences
    /// The paste being typed, for the window's "Pasting… Stop" notice; nil when none is.
    @Published private(set) var pasteProgress: RemotePasteQueue.Progress?
    /// Keyboard › Type Snippet's runs, one at a time; their text goes through `remotePaste`.
    private let snippetRunner = SnippetRunner()
    /// The name of the snippet being typed, for the window's "Typing… Stop" notice; nil when none
    /// is.
    @Published private(set) var typingSnippetName: String?
    /// Told when a paste past `largePasteThreshold` characters or a snippet ends; the session
    /// sends it as a notification.
    var notify: ((OverlookNotificationEvent) -> Void)?
    /// A paste past `largePasteThreshold` characters, held until it is confirmed or cancelled.
    @Published private(set) var pendingLargePaste: PendingPaste?

    struct PendingPaste {
        let text: String
        let characterCount: Int
        let after: Task<Void, Never>?
        /// Paste Slowly to Target (⌥⇧⌘V).
        let slowly: Bool
    }

    /// More than this many characters is asked about first: the device types them one key at a
    /// time, and a clipboard holding a log or a file can take many minutes to type.
    static let largePasteThreshold = 2_000
    /// True when no paste is queued or being typed.
    var isPasteIdle: Bool { remotePaste.isIdle }
    /// Tries the HID socket again after it drops, until one opens (`scheduleHIDReconnect`).
    private var hidReconnectTask: Task<Void, Never>?
    /// When those tries happen. Internal so tests can shorten it.
    var hidReconnectSchedule = HIDReconnectSchedule.standard
    /// True from when the quick tries run out until a socket opens: one log line says the retries
    /// have slowed down and one says the socket is back, however long that takes.
    private var isRetryingHIDSlowly = false
    private var acceptsHIDCommands = true
    /// Commands queued on `hidCommandTail` and not yet sent; sampled into telemetry with each pong.
    private var hidQueueDepth = 0
    /// The mouse mode the device itself last reported in a `hid` event. When present it wins over
    /// the WebUI config value: relative reports sent to a device in absolute mode are dropped.
    private var deviceReportedAbsoluteMouse: Bool?

    private struct PendingAbsoluteMouseMove {
        let toX: Int
        let toY: Int
    }

    private struct PendingRelativeMouseMove {
        var deltaX: Int
        var deltaY: Int
    }

    /// Scales trackpad and Magic Mouse scrolling down to wheel steps; see `ScrollAccumulator`.
    private var scrollAccumulator = ScrollAccumulator()

    private var pendingAbsoluteMouseMove: PendingAbsoluteMouseMove?
    private var pendingRelativeMouseMove: PendingRelativeMouseMove?
    private var mouseMoveSenderTask: Task<Void, Never>?
    private static let mouseMoveSendIntervalNs: UInt64 = 8_333_333

    // Relative mouse mode: fractional delta carried between HID reports, and the
    // remote-pixels-per-view-point scale last measured from the video surface.
    private var relativeResidual = CGSize.zero
    private var relativeDeltaScale: CGFloat = 1.0

    // Pointer lock (relative mode only).
    private var captureClickButton: MouseButton?
    private var heldRelativeButtons: Set<MouseButton> = []
    private var pointerLockObservers: [NSObjectProtocol] = []
    private var isCursorHidden = false
    private var deviceEventTask: Task<Void, Never>?
    private var deviceMouseModeRefreshDebounce: Task<Void, Never>?

    /// Control+Option alone releases a captured pointer (VMware / Parallels convention); see
    /// `PointerReleaseChord` for when.
    nonisolated static let pointerReleaseChord: NSEvent.ModifierFlags = PointerReleaseChord.modifiers
    private var pointerRelease = PointerReleaseChord()

    private var pendingCommandKeyCode: UInt16?
    private var activeCommandKeyCode: UInt16?
    private var commandKeySentToRemote: Bool = false
    /// Whether the ⌘ being held back was used here (one of Overlook's ⌘ chords or a remote keyboard
    /// action) or with a click: its release then sends nothing. A ⌘ pressed and let go on its own
    /// is a tap of the target's Windows/Super key, which opens the Start menu on Windows.
    private var pendingCommandWasUsed: Bool = false
    private var suppressedKeyUps: Set<UInt16> = []

    /// Keys pressed on the target and not yet released, by kvmd key name. Released when capture
    /// stops or Overlook loses focus: the key-up would otherwise go to another app and the key
    /// would stay down on the target.
    private var remoteHeldKeys: Set<String> = []
    private var keyboardFocusObservers: [NSObjectProtocol] = []
    /// Mouse buttons pressed on the target and not yet released, in either mouse mode. Released
    /// when this window stops being key, for the same reason as `remoteHeldKeys`.
    private var remoteHeldButtons: Set<MouseButton> = []

    /// Caps Lock as the target last reported it through its keyboard LEDs; nil until reported.
    private var remoteCapsLockLED: Bool?
    /// Cleared when a corrective tap did not move the LED. Some targets (firmware setup screens,
    /// some BIOSes) never drive the keyboard LEDs, and correcting against a stale report would
    /// toggle Caps Lock every time the window came forward.
    private var remoteCapsLockLEDIsLive = true
    private var capsLockVerifyTask: Task<Void, Never>?

    @Published var isKeyboardCaptureEnabled = false
    @Published var isMouseCaptureEnabled = false

    /// Whether a client handed over opens the HID socket. Only the tests turn it off, to drive
    /// the HTTP paths (paste over `hid/print`) and watch `sentInputObserver` with no socket to the
    /// stub device. Without a socket, keys, clicks and scrolls go nowhere.
    var opensHIDSocket = true

    @Published private(set) var isGLKVMAbsoluteMouseMode = true
    /// The device's mouse jiggler as the device last reported it: in a `hid` event on the HID
    /// socket, or read by the settings panel. Nil until the device has said.
    @Published private(set) var deviceJiggler: GLKVMJigglerState?
    @Published private(set) var isPointerLocked = false

    /// View only (⇧⌘M, View › View Only, the toolbar's eye): this window shows the target and sends
    /// it nothing. Keyboard and mouse capture are stopped and cannot start again, so no key,
    /// click, scroll, paste, boot-key tap or display wake goes out, whichever path asks. Releases
    /// still go out, so nothing is left held. Set through `setViewOnly`; `ConsoleSession` decides
    /// when, and turns it off again for every new connection.
    @Published private(set) var isViewOnly = false

    /// The event tap that sends macOS's own shortcuts to the target (Settings › Input), installed
    /// only while `SystemShortcutTapPolicy.wantsTap` (`updateSystemShortcutTap`). While it is, it
    /// hands every key event to `handleTappedKeyEvent`, which takes it: macOS acts on none of
    /// them, and the app (with its local key monitor) gets none of them either, so each key goes
    /// to the target once, by the one path. Overlook's own chords and ⌃⌥ go through that path
    /// too. Internal so tests can stand in one that installs nothing.
    var systemShortcutTap: SystemShortcutTapping = SystemShortcutTap() {
        didSet {
            oldValue.remove()
            configureSystemShortcutTap()
            updateSystemShortcutTap()
        }
    }
    /// Whether macOS allows Overlook Accessibility access, and whether Overlook is the active app.
    /// Only the tests replace them.
    var isAccessibilityTrusted: () -> Bool = { AXIsProcessTrusted() }
    var isAppActive: () -> Bool = { NSApp.isActive }
    /// Menus being tracked (the menu bar's, say): their keys are left to them.
    private var openMenuCount = 0
    private var menuObservers: [NSObjectProtocol] = []
    private var systemShortcutsWatch: AnyCancellable?
    private var didLogTapRefusal = false

    /// Whether a new HID socket wakes the target's display; see `wakeTargetDisplayIfWanted`.
    let connectionPreferences: ConnectionPreferences
    /// Reads the device's Keyboard Control setting before a display wake, and sends it.
    private var displayWakeTask: Task<Void, Never>?

    /// Relative-mode settings on this Mac, shared with every other window and with Settings › Input.
    /// Read on every captured mouse move, so a change made anywhere applies here at once.
    let inputPreferences: InputPreferences

    /// Multiplier applied to relative mouse movement. With accelerated input it sits on top of the
    /// view-to-remote scale; with unaccelerated input it is the only factor. Kept in
    /// `inputPreferences`, so every window uses the same value.
    var relativeSensitivity: Double {
        get { inputPreferences.relativeSensitivity }
        set { inputPreferences.relativeSensitivity = newValue }
    }

    /// Send the mouse's raw movement counts (kCGEventUnacceleratedPointerMovementX/Y) instead of
    /// macOS-accelerated deltas, so the target applies its own pointer settings once. Falls back
    /// to accelerated deltas per event when the system does not provide counts. Kept in
    /// `inputPreferences`.
    var useUnacceleratedRelativeInput: Bool {
        get { inputPreferences.useUnacceleratedRelativeInput }
        set { inputPreferences.useUnacceleratedRelativeInput = newValue }
    }

    var isRelativeMouseMode: Bool {
        !isGLKVMAbsoluteMouseMode
    }

    /// The session's handle on the connection log; every line from here names its device.
    let log: SessionLog

    /// Boot-key tapping for this session (Keyboard › Tap Boot Key, and the No Signal overlay). Its
    /// presses and releases go out through `sendKeyEvent`, in order with everything else.
    let bootKeys: BootKeyTapper

    /// `defaults` is for tests, which pass a scratch suite; the app takes `AppEnvironment.defaults`,
    /// whose settings objects are the shared ones (`InputPreferences.shared`). A test that wants
    /// two input managers on one settings object passes `inputPreferences`. `log` is the
    /// session's (tests pass one on a log kept in memory); an input manager on its own logs to the
    /// app's log under a session of its own.
    init(
        defaults: UserDefaults = AppEnvironment.defaults,
        inputPreferences: InputPreferences? = nil,
        connectionPreferences: ConnectionPreferences? = nil,
        log: SessionLog? = nil
    ) {
        self.inputPreferences = inputPreferences ?? .forDefaults(defaults)
        self.connectionPreferences = connectionPreferences ?? .forDefaults(defaults)
        self.log = log ?? SessionLog(destination: .shared)
        bootKeys = BootKeyTapper(preferences: BootKeyPreferences(defaults: defaults), log: self.log)
        slowTypingPreferences = SlowTypingPreferences(defaults: defaults)
        commandTapPreferences = CommandTapPreferences(defaults: defaults)
        bootKeys.send = { [weak self] key, isDown in
            self?.sendBootKey(key, isDown: isDown)
        }

        configureSystemShortcutTap()
        remotePaste.onProgress = { [weak self] progress in
            self?.pasteProgress = progress
        }
        snippetRunner.onRunning = { [weak self] name in
            self?.typingSnippetName = name
        }
        // `@Published` sends the new value before it is stored, so it is passed along.
        systemShortcutsWatch = self.inputPreferences.$sendsSystemShortcuts
            .dropFirst()
            .sink { [weak self] enabled in
                self?.updateSystemShortcutTap(enabled: enabled)
            }
        let center = NotificationCenter.default
        menuObservers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.openMenuCount += 1 }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.openMenuCount = max(0, self.openMenuCount - 1)
                }
            },
        ]
    }
    
    func setup(with webRTCManager: WebRTCManager) {
        self.webRTCManager = webRTCManager
    }

    /// The panel's telemetry model; the device group of it is ours to write.
    private var telemetry: StreamTelemetryModel? { webRTCManager?.telemetry }

    /// The last link state written to the log, so a per-pong publish doesn't log per pong.
    private var lastLoggedHIDLink: StreamTelemetry.HIDLink?

    private func publishHIDLink(_ link: StreamTelemetry.HIDLink) {
        if lastLoggedHIDLink != link {
            lastLoggedHIDLink = link
            switch link {
            case .connected:
                self.log.info(.hid, "HID link connected")
            case .connecting:
                self.log.info(.hid, "HID link connecting")
            case .reconnecting:
                self.log.warning(.hid, "HID link reconnecting")
            case .disconnected:
                self.log.notice(.hid, "HID link disconnected")
            }
        }
        telemetry?.update { snapshot in
            snapshot.hidLink = link
            snapshot.hidQueueDepth = hidQueueDepth
            if link != .connected {
                snapshot.hidRoundTripMs = nil
            }
        }
    }

    func setGLKVMClient(_ client: GLKVMClient?) {
        // The connect path hands the client over, and the window passes on every change of it
        // too (it is the one that hears about a forgotten device). The second hand-over of the
        // same client must not reset what the first set up — above all the mouse mode the device
        // has since reported over the socket.
        if let client, client === glkvmClient { return }
        // Tapping belongs to the device it was started on; its release goes out on that device's
        // socket before the socket is let go of.
        bootKeys.stop(.disconnected)
        // A paste or a snippet belongs to the device it was started on. It must not go on typing
        // after a disconnect, or into a target this window no longer shows.
        snippetRunner.cancelAll()
        remotePaste.cancelAll()
        pendingLargePaste = nil
        mouseModeRefreshTask?.cancel()
        mouseModeRefreshTask = nil
        // The shortcuts are the previous device's; the new one's come with its settings.
        if client !== glkvmClient {
            kvmShortcuts = []
        }
        cancelDisplayWake()
        unlockPointer()
        if client !== glkvmClient {
            // The HID socket belongs to the previous device; a still-connected one would otherwise
            // be kept, sending input to the old device while the video shows the new one.
            disconnectGLKVMWebSocket()
        }
        glkvmClient = client
        resetRemoteKeyboardState()
        deviceReportedAbsoluteMouse = nil
        deviceJiggler = nil
        isGLKVMAbsoluteMouseMode = true
        pendingAbsoluteMouseMove = nil
        pendingRelativeMouseMove = nil
        relativeResidual = .zero
        if client == nil {
            // View only belongs to the connection; the next one starts with input on.
            setViewOnly(false)
            disconnectGLKVMWebSocket()
            return
        }
        Task { [weak self] in
            await self?.reconnectGLKVMWebSocketIfNeeded()
        }
        refreshMouseModeFromDevice()
    }

    /// Turns view only on or off. On, capture stops through its normal stop paths first, so held
    /// keys and buttons are released on the target and a captured pointer is let go; boot-key
    /// tapping stops with its key up, and a paste still being typed is cancelled. Off lifts the
    /// gate only: whoever turns it off starts capture again (`ConsoleSession.setViewOnly`).
    func setViewOnly(_ viewOnly: Bool) {
        guard viewOnly != isViewOnly else { return }
        if viewOnly {
            bootKeys.stop(.viewOnly)
            snippetRunner.cancelAll()
            remotePaste.cancelAll()
            pendingLargePaste = nil
            cancelDisplayWake()
            stopFullInputCapture()
            // A move already accumulated for the sender must not go out after this.
            pendingAbsoluteMouseMove = nil
            pendingRelativeMouseMove = nil
            relativeResidual = .zero
        }
        isViewOnly = viewOnly
        bootKeys.isStartAllowed = !viewOnly
    }

    /// Re-reads `is_absolute_mouse` from the WebUI config. Runs on connect and on every
    /// mouse-capture start. It is the fallback: once the device has reported its live mouse mode
    /// over the HID socket (`hid` event), that report is authoritative and this read is ignored.
    /// Until either arrives the mode stays absolute.
    func refreshMouseModeFromDevice() {
        guard let client = glkvmClient else { return }
        mouseModeRefreshTask?.cancel()
        mouseModeRefreshTask = Task { [weak self, weak client] in
            guard let client else { return }
            guard let config = try? await client.getSystemConfig() else { return }
            await MainActor.run {
                guard let self, self.glkvmClient === client else { return }
                self.applyConfiguredMouseMode(isAbsolute: config.isAbsoluteMouse)
                self.noteKVMShortcuts(config.shortcuts, from: client)
            }
        }
    }

    /// The WebUI config's mouse mode. Applied only until the device has reported its live mode
    /// over the HID socket; from then on the report is authoritative.
    func applyConfiguredMouseMode(isAbsolute: Bool) {
        guard deviceReportedAbsoluteMouse == nil else { return }
        setGLKVMAbsoluteMouseMode(isAbsolute)
    }

    /// The jiggler state the device reported. `hid` events come with every LED or link change, so
    /// an unchanged state is not published again.
    func applyDeviceJigglerState(_ state: GLKVMJigglerState) {
        guard deviceJiggler != state else { return }
        deviceJiggler = state
    }

    func setGLKVMAbsoluteMouseMode(_ isAbsolute: Bool) {
        guard isGLKVMAbsoluteMouseMode != isAbsolute else { return }
        if isAbsolute {
            unlockPointer()
        }
        isGLKVMAbsoluteMouseMode = isAbsolute
        pendingAbsoluteMouseMove = nil
        pendingRelativeMouseMove = nil
        relativeResidual = .zero
    }

    func handleVideoMouseMove(pointInView: CGPoint, deltaInView: CGSize = .zero, viewSize: CGSize, videoSize: CGSize?) {
        guard isMouseCaptureEnabled, focusGate.admitsPointerMotion else { return }
        if isRelativeMouseMode {
            // Relative mode forwards movement only while the pointer is locked, and the locked path
            // reads deltas from the event monitor. Here we just keep the remote-pixels-per-point
            // scale current so a capture that starts later uses the right value.
            relativeDeltaScale = computeRelativeDeltaScale(viewSize: viewSize, videoSize: videoSize)
            return
        }
        let normalized = normalizePointInViewToVideo(pointInView: pointInView, viewSize: viewSize, videoSize: videoSize)
        let moveEvent = MouseMoveEvent(position: normalized, delta: deltaInView, timestamp: CACurrentMediaTime())
        enqueueAbsoluteMouseMoveEvent(moveEvent)
    }

    private func enqueueAbsoluteMouseMoveEvent(_ event: MouseMoveEvent) {
        guard isNormalized(event.position) else { return }
        let (toX, toY) = glkvmAbsolutePoint(fromNormalized: event.position)
        pendingAbsoluteMouseMove = PendingAbsoluteMouseMove(toX: toX, toY: toY)
        if mouseMoveSenderTask == nil {
            startMouseMoveSender()
        }
    }

    /// Accumulates a scaled relative delta and queues whole-count movement for the sender.
    /// The fractional remainder is carried forward so slow movement is not rounded away.
    private func accumulateRelativeDelta(_ delta: CGSize) {
        relativeResidual.width += delta.width
        relativeResidual.height += delta.height

        let deltaX = Int(relativeResidual.width.rounded(.towardZero))
        let deltaY = Int(relativeResidual.height.rounded(.towardZero))
        relativeResidual.width -= CGFloat(deltaX)
        relativeResidual.height -= CGFloat(deltaY)
        guard deltaX != 0 || deltaY != 0 else { return }

        if var pending = pendingRelativeMouseMove {
            pending.deltaX += deltaX
            pending.deltaY += deltaY
            pendingRelativeMouseMove = pending
        } else {
            pendingRelativeMouseMove = PendingRelativeMouseMove(deltaX: deltaX, deltaY: deltaY)
        }

        if mouseMoveSenderTask == nil {
            startMouseMoveSender()
        }
    }

    private func startMouseMoveSender() {
        guard mouseMoveSenderTask == nil else { return }

        let sendIntervalNs = Self.mouseMoveSendIntervalNs

        mouseMoveSenderTask = Task.detached(priority: .userInitiated) { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }

                let snapshot: (
                    absoluteMove: PendingAbsoluteMouseMove?,
                    relativeMove: PendingRelativeMouseMove?,
                    isAbsoluteMouseMode: Bool,
                    ws: GLKVMClient.WebSocketClient?
                ) = await MainActor.run {
                    let absoluteMove = self.pendingAbsoluteMouseMove
                    let relativeMove = self.pendingRelativeMouseMove
                    self.pendingAbsoluteMouseMove = nil
                    self.pendingRelativeMouseMove = nil
                    return (
                        absoluteMove,
                        relativeMove,
                        self.isGLKVMAbsoluteMouseMode,
                        self.glkvmWebSocketClient
                    )
                }

                let hasMove = snapshot.isAbsoluteMouseMode ? snapshot.absoluteMove != nil : snapshot.relativeMove != nil
                guard hasMove else {
                    await MainActor.run {
                        self.mouseMoveSenderTask = nil
                    }
                    return
                }

                if let ws = snapshot.ws {
                    // Wait for the move to go out before taking the next snapshot: on a slow link
                    // the moves coalesce in `pending…` instead of piling up in the queue.
                    let sent: Task<Void, Never>?
                    if snapshot.isAbsoluteMouseMode, let move = snapshot.absoluteMove {
                        sent = await MainActor.run {
                            self.enqueueHIDCommand(label: "mouse move") {
                                try await ws.sendHidMouseMove(toX: move.toX, toY: move.toY)
                            }
                        }
                    } else if let move = snapshot.relativeMove {
                        sent = await MainActor.run {
                            self.enqueueHIDCommand(label: "relative mouse move") {
                                try await Self.sendRelativeMouseMove(move, through: ws)
                            }
                        }
                    } else {
                        sent = nil
                    }
                    await sent?.value
                }

                try? await Task.sleep(nanoseconds: sendIntervalNs)
            }
        }
    }

    private func stopMouseMoveSender() {
        pendingAbsoluteMouseMove = nil
        pendingRelativeMouseMove = nil
        relativeResidual = .zero
        mouseMoveSenderTask?.cancel()
        mouseMoveSenderTask = nil
    }

    func handleVideoMouseButton(button: MouseButton, isDown: Bool, pointInView: CGPoint, viewSize: CGSize, videoSize: CGSize?) {
        guard isMouseCaptureEnabled else { return }
        // A click on a window that is not key only brings it forward. A release goes out only for
        // a press made here, while this window was key; one already released when the window
        // lost key status is not sent again.
        guard focusGate.admitButton(button, isDown: isDown) else { return }
        // A click that takes the full-screen controls down is Overlook's, press and release.
        if isDown, onVideoMouseDown?() == true {
            suppressedButtons.insert(button)
            return
        }
        if !isDown, suppressedButtons.remove(button) != nil { return }
        if isDown {
            // ⌃⌥-click is the target's: letting go of ⌃⌥ after it does not release the pointer.
            pointerRelease.otherInputPressed()
            // ⌘-click: letting go of ⌘ afterwards is not a tap of it.
            if pendingCommandKeyCode != nil { pendingCommandWasUsed = true }
        }

        if isRelativeMouseMode {
            if !isPointerLocked {
                // The click that captures the pointer is not forwarded: the remote cursor is not
                // where the local click landed.
                if isDown {
                    relativeDeltaScale = computeRelativeDeltaScale(viewSize: viewSize, videoSize: videoSize)
                    if lockPointer() {
                        captureClickButton = button
                    }
                }
                return
            }
            if let captureButton = captureClickButton, button == captureButton, !isDown {
                captureClickButton = nil
                return
            }
            if isDown {
                heldRelativeButtons.insert(button)
            } else {
                heldRelativeButtons.remove(button)
            }
        }

        let normalized = normalizePointInViewToVideo(pointInView: pointInView, viewSize: viewSize, videoSize: videoSize)
        let buttonEvent = MouseButtonEvent(button: button, isDown: isDown, position: normalized, timestamp: CACurrentMediaTime())
        sendMouseButtonEvent(buttonEvent)
    }

    /// The only way scrolling reaches the target, in absolute mode and with the pointer locked
    /// in relative mode alike: the locked cursor stays frozen over the video view, so its
    /// `scrollWheel` keeps receiving the events.
    func handleVideoMouseScroll(_ input: ScrollWheelInput) {
        // Scrolling reaches the window under the pointer whether or not it is key.
        guard isMouseCaptureEnabled, focusGate.admitsPointerMotion else { return }
        if isRelativeMouseMode, !isPointerLocked { return }
        // Physical direction out: the Mac's Natural Scrolling is taken off before anything else,
        // and the target applies its own preference, as it would for a mouse plugged into it.
        // Trackpad scroll speed is read on every event, so a change in Settings applies at once.
        let pointsPerStep = ScrollAccumulator.stepSize(speed: inputPreferences.trackpadScrollSpeed)
        guard let steps = scrollAccumulator.add(input.physicalDirection, pointsPerStep: pointsPerStep) else { return }
        // From here on the steps are in the target's direction, not the Mac's.
        let target = Self.targetScrollSteps(macDeltaX: steps.deltaX, macDeltaY: steps.deltaY)
        sendMouseScroll(deltaX: target.deltaX, deltaY: target.deltaY)
    }

    /// Turns wheel steps in the Mac's direction into the target's, the one place this happens.
    ///
    /// The steps come in physical direction, as macOS reports scrolling with Natural Scrolling
    /// off (`ScrollWheelInput.physicalDirection` has already taken it off). Vertically the Mac
    /// and the target agree: a positive `scrollingDeltaY` scrolls up on the Mac, and a positive
    /// USB HID Wheel value scrolls up on the target. Horizontally they are opposite: a positive
    /// `scrollingDeltaX` scrolls left on the Mac, but a positive HID AC Pan value scrolls right
    /// (Windows `WM_MOUSEHWHEEL` and Linux `REL_HWHEEL` are positive-right too). kvmd puts the
    /// wheel numbers into the USB report unchanged, so X is negated here and Y is not.
    ///
    /// This runs after `ScrollAccumulator` has turned lines or points into steps, so it applies
    /// once to every path: notched wheel and trackpad, absolute mode and locked relative mode.
    nonisolated static func targetScrollSteps(macDeltaX: CGFloat, macDeltaY: CGFloat) -> (deltaX: CGFloat, deltaY: CGFloat) {
        (-macDeltaX, macDeltaY)
    }

    func disconnectGLKVMWebSocket() {
        cancelDisplayWake()
        unlockPointer()
        stopMouseMoveSender()
        deviceEventTask?.cancel()
        deviceEventTask = nil
        hidReconnectTask?.cancel()
        hidReconnectTask = nil
        isRetryingHIDSlowly = false
        let ws = glkvmWebSocketClient
        glkvmWebSocketClient = nil
        telemetry?.update { $0.clearDevice() }
        if let ws {
            enqueueHIDCommand(label: "release inputs") {
                // A socket whose handshake never completed has nothing held on the device, and a
                // send on it would sit in the queue until URLSession gives up on the connect.
                guard await ws.isConnected else { return }
                try await ws.releaseAllHIDInputs()
            }
        }
        Task { [weak self] in
            await self?.hidCommandTail?.value
            await ws?.disconnect()
        }
    }

    /// Quiesces input for process exit: stops capturing, lets queued HID commands drain, releases
    /// every key and button still held on the remote, then closes the HID socket. Nothing is
    /// accepted for sending afterwards. A stuck socket cannot hold this up for long: the first
    /// frame it does not take times out (see `WebSocketClient.Timing`) and closes it, and
    /// everything queued behind fails at once.
    func shutdown() async {
        bootKeys.stop(.disconnected)
        snippetRunner.cancelAll()
        remotePaste.cancelAll()
        pendingLargePaste = nil
        cancelDisplayWake()
        stopFullInputCapture()  // unlocks the pointer, which queues releases for held buttons
        stopMouseMoveSender()
        mouseModeRefreshTask?.cancel()
        mouseModeRefreshTask = nil
        deviceMouseModeRefreshDebounce?.cancel()
        deviceMouseModeRefreshDebounce = nil
        deviceEventTask?.cancel()
        deviceEventTask = nil
        hidReconnectTask?.cancel()
        hidReconnectTask = nil
        isRetryingHIDSlowly = false

        let ws = glkvmWebSocketClient
        glkvmWebSocketClient = nil
        telemetry?.update { $0.clearDevice() }
        if let ws {
            enqueueHIDCommand(label: "release inputs") {
                guard await ws.isConnected else { return }
                try await ws.releaseAllHIDInputs()
            }
        }
        acceptsHIDCommands = false

        await hidCommandTail?.value
        hidCommandTail = nil
        await ws?.disconnect()
    }

    func startKeyboardCapture() {
        guard !isViewOnly else { return }
        defer { updateSystemShortcutTap() }
        guard keyEventMonitor == nil else {
            isCapturing = true
            isKeyboardCaptureEnabled = true
            syncRemoteCapsLock()
            return
        }

        isCapturing = true
        isKeyboardCaptureEnabled = true

        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.routeMonitoredKeyEvent(event)
        }

        // A local monitor sees nothing while another app is active, so a key held when focus
        // leaves never gets its key-up, and Caps Lock can be toggled behind our back.
        let center = NotificationCenter.default
        keyboardFocusObservers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.releaseRemoteHeldKeys()
                    self?.updateSystemShortcutTap()
                }
            },
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.syncRemoteCapsLock()
                    self?.updateSystemShortcutTap()
                }
            },
        ]
        syncRemoteCapsLock()
    }

    func stopKeyboardCapture() {
        isKeyboardCaptureEnabled = false

        if let monitor = keyEventMonitor {
            NSEvent.removeMonitor(monitor)
            keyEventMonitor = nil
        }
        for observer in keyboardFocusObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        keyboardFocusObservers.removeAll()
        releaseRemoteHeldKeys()
        updateSystemShortcutTap()

        if !isMouseCaptureEnabled {
            isCapturing = false
        }
    }
    
    func startMouseCapture() {
        guard !isViewOnly else { return }
        isCapturing = true
        isMouseCaptureEnabled = true
        refreshMouseModeFromDevice()
    }
    
    func stopMouseCapture() {
        unlockPointer()
        isMouseCaptureEnabled = false
        
        if let monitor = mouseEventMonitor {
            NSEvent.removeMonitor(monitor)
            mouseEventMonitor = nil
        }
        
        if !isKeyboardCaptureEnabled {
            isCapturing = false
        }
    }
    
    /// What the key monitor does with an event: handle it and keep it from the window while
    /// capture is on, or return it untouched. A local monitor sees every window's events, so one
    /// for another window — another console's, or a sheet's — is returned untouched for that
    /// window's own handling. Internal so the tests can drive it with synthesized events.
    ///
    /// Whether the event is kept is decided before it is handled: a chord can stop capture while
    /// it is handled (⇧⌘M turns view only on, ⇧⌘T brings up the snippet's overlay), and its
    /// key-down handed back then would reach the menu item of the same chord, which would undo it.
    func routeMonitoredKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard focusGate.owns(eventWindowNumber: event.windowNumber) else { return event }
        let wasCapturing = isKeyboardCaptureEnabled
        handleKeyEvent(event)
        return wasCapturing ? nil : event
    }

    // MARK: - macOS shortcuts to the target

    private func configureSystemShortcutTap() {
        systemShortcutTap.handle = { [weak self] event in
            self?.handleTappedKeyEvent(event) ?? false
        }
        systemShortcutTap.onReenabled = { [weak self] in
            guard let self else { return }
            // Keys may have gone up while the tap was off; nothing is left held on the target.
            self.log.notice(.hid, "macOS turned the shortcut event tap off; it is back on, and held keys were released")
            self.releaseRemoteHeldKeys()
        }
    }

    /// Installs the system-shortcut tap when `SystemShortcutTapPolicy.wantsTap`, and removes it
    /// otherwise. Runs whenever one of the things it depends on may have changed: capture starting
    /// or stopping (view only included), this window becoming or stopping being key, Overlook
    /// becoming or stopping being the active app, and the setting. `enabled` is the setting's new
    /// value while it is changing.
    func updateSystemShortcutTap(enabled: Bool? = nil) {
        let wanted = SystemShortcutTapPolicy.wantsTap(
            isEnabled: enabled ?? inputPreferences.sendsSystemShortcuts,
            isAccessAllowed: isAccessibilityTrusted(),
            isAppActive: isAppActive(),
            isWindowKey: focusGate.isWindowKey,
            isCapturingKeys: isKeyboardCaptureEnabled,
            isViewOnly: isViewOnly
        )
        if wanted {
            guard !systemShortcutTap.isInstalled else { return }
            if systemShortcutTap.install() {
                didLogTapRefusal = false
            } else if !didLogTapRefusal {
                didLogTapRefusal = true
                log.warning(.hid, "macOS refused the event tap for macOS shortcuts; they stay with this Mac")
            }
        } else if systemShortcutTap.isInstalled {
            systemShortcutTap.remove()
        }
    }

    /// A key event from the system-shortcut tap. Taken (true) while this window's keys are going
    /// to the target and no menu is open: it is handled exactly as the local key monitor handles
    /// one, Overlook's chords and ⌃⌥ included, and goes nowhere else. Otherwise it is left to
    /// macOS and the app as it was.
    func handleTappedKeyEvent(_ cgEvent: CGEvent) -> Bool {
        guard SystemShortcutTapPolicy.takesEvent(
            isAppActive: isAppActive(),
            isWindowKey: focusGate.isWindowKey,
            isCapturingKeys: isKeyboardCaptureEnabled,
            isViewOnly: isViewOnly,
            isMenuOpen: openMenuCount > 0
        ), let event = NSEvent(cgEvent: cgEvent) else { return false }
        handleKeyEvent(event)
        return true
    }

    // MARK: - The session's window

    /// Follows the session's window: which one it is, and when it becomes and stops being key.
    /// `ConsoleSession` calls this once the window exists, and with nil when it closes.
    func attach(to window: NSWindow?) {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
        if focusGate.isWindowKey {
            windowDidResignKey()
        }
        self.window = window
        guard let window else { return }

        let center = NotificationCenter.default
        windowObservers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let window = note.object as? NSWindow else { return }
                    self?.windowDidBecomeKey(windowNumber: window.windowNumber)
                }
            },
            // Also posted when Overlook stops being the active app, so this covers that too.
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.windowDidResignKey()
                }
            },
        ]
        if window.isKeyWindow {
            windowDidBecomeKey(windowNumber: window.windowNumber)
        }
    }

    /// The window came forward: from now on its events are this session's. Caps Lock may have
    /// been toggled while another window or app had the keyboard, so it is brought back into line
    /// as when Overlook itself comes forward. Modifiers are not pressed on the target here: one
    /// held across the switch was pressed for the other window, and its release is not ours.
    func windowDidBecomeKey(windowNumber: Int) {
        focusGate.windowDidBecomeKey(windowNumber: windowNumber)
        syncRemoteCapsLock()
        // Accessibility access may have been given meanwhile, in System Settings.
        updateSystemShortcutTap()
    }

    /// The window stopped being key, to another console, a sheet, or another app. Its keys'
    /// and buttons' releases will go elsewhere, so everything held on this target is released now
    /// and a captured pointer is let go.
    func windowDidResignKey() {
        focusGate.windowDidResignKey()
        pointerRelease.reset()
        // The gate drops the releases of presses made before this; nothing is left to keep.
        suppressedButtons.removeAll()
        releaseRemoteHeldKeys()
        unlockPointer()
        releaseRemoteHeldButtons()
        updateSystemShortcutTap()
    }

    private func handleKeyEvent(_ event: NSEvent) {
        guard isKeyboardCaptureEnabled else { return }

        switch event.type {
        case .keyDown, .keyUp:
            let keyCode = event.keyCode
            let isKeyDown = event.type == .keyDown
            let modifiers = event.modifierFlags

            // A release (or repeat) of a key pressed while another window was key belongs to
            // nobody: that window has already released it on its own target.
            guard focusGate.admitKey(keyCode, isDown: isKeyDown, isRepeat: event.isARepeat) else { return }

            if !isKeyDown, suppressedKeyUps.contains(keyCode) {
                suppressedKeyUps.remove(keyCode)
                return
            }

            if isKeyDown {
                // A key pressed with ⌃⌥ held makes it a chord of its own (⌃⌥⌘B, ⌃⌥←): letting go
                // of ⌃⌥ afterwards does not release the pointer.
                pointerRelease.otherInputPressed()
                // The repeats of a press Overlook kept are kept too, whatever is held by now.
                if event.isARepeat, suppressedKeyUps.contains(keyCode) { return }
            }

            // Escape takes the full-screen controls down when they are up, and goes no further.
            if isKeyDown, !event.isARepeat, keyCode == FullScreenControlsModel.escapeKeyCode,
               modifiers.intersection(Self.chordModifiers).isEmpty, onEscape?() == true {
                suppressedKeyUps.insert(keyCode)
                return
            }

            if isKeyDown, modifiers.contains(.command) {
                // Overlook's own chords, kept rather than sent; see `InterceptedChord`.
                // Matched by letter on the current layout; the key itself still goes to the
                // target by position (key code), where the target's own layout applies.
                if let chord = Self.interceptedChord(keyCode: keyCode, modifiers: modifiers, layouts: shortcutLayouts) {
                    // Once per physical press: the auto-repeats of a held chord are swallowed
                    // here, so a held ⇧⌘V pastes once, ⇧⌘C toggles copy mode once and ⇧⌘R cannot
                    // toggle twice. They still never reach the target.
                    guard !event.isARepeat else { return }
                    prepareForLocalCommandShortcut()
                    suppressedKeyUps.insert(keyCode)
                    switch chord {
                    case .copyMode:
                        onLocalShortcut?(.toggleCopyMode)
                    case .paste:
                        // ⇧ went to the target when it was pressed, before V made this a chord.
                        // The device types the paste under whatever the target holds, so ⇧ is let
                        // go first; otherwise every letter would come out shifted.
                        pasteClipboardToRemote(after: releaseRemoteModifiers(Self.shiftKeys))
                    case .pasteSlowly:
                        // ⇧ and ⌥ both went to the target; both are let go before it types.
                        pasteClipboardToRemote(after: releaseRemoteModifiers(Self.shiftKeys.union(Self.optionKeys)), slowly: true)
                    case .saveScreenshot:
                        onLocalShortcut?(.saveScreenshot)
                    case .toggleRecording:
                        onLocalShortcut?(.toggleRecording)
                    case .copyTextFromArea:
                        onLocalShortcut?(.copyTextFromArea)
                    case .toggleFullScreenControls:
                        onLocalShortcut?(.toggleFullScreenControls)
                    case .toggleViewOnly:
                        // ⇧ went to the target when it was pressed. Turning view only on stops
                        // capture, which releases it with everything else held there.
                        onLocalShortcut?(.toggleViewOnly)
                    case .toggleCleanView:
                        onLocalShortcut?(.toggleCleanView)
                    // The termination path releases held keys and hangs up before the process
                    // exits.
                    case .quit:
                        terminateApp()
                    }
                    return
                }

                if let pending = pendingCommandKeyCode,
                   commandKeySentToRemote == false,
                   let ws = glkvmWebSocketClient,
                   let metaKey = glkvmKeyForMacKeyCode(pending),
                   let keyName = glkvmKeyForMacKeyCode(keyCode) {
                    if !event.isARepeat {
                        bootKeys.operatorPressedKey()
                    }
                    activeCommandKeyCode = pending
                    pendingCommandKeyCode = nil
                    commandKeySentToRemote = true
                    remoteHeldKeys.insert(metaKey)
                    remoteHeldKeys.insert(keyName)

                    enqueueHIDCommand(label: "key combination") {
                        try await ws.sendHidKey(key: metaKey, state: true)
                        try await ws.sendHidKey(key: keyName, state: true)
                    }
                    return
                }

                flushPendingCommandKeyIfNeeded(timestamp: event.timestamp, modifiers: modifiers)
            }

            if isKeyDown, !event.isARepeat {
                // A key of the operator's own ends boot-key tapping, which releases its key first.
                bootKeys.operatorPressedKey()
            }

            let keyEvent = KeyEvent(
                keyCode: keyCode,
                isKeyDown: isKeyDown,
                modifiers: modifiers,
                timestamp: event.timestamp
            )

            sendKeyEvent(keyEvent)

        case .flagsChanged:
            releasePointerLockIfChordCompleted(event.modifierFlags)
            let keyCode = event.keyCode
            guard let keyName = glkvmKeyForMacKeyCode(keyCode) else { return }

            let flags = event.modifierFlags
            let isDown: Bool
            switch keyName {
            case "ShiftLeft", "ShiftRight", "ControlLeft", "ControlRight", "AltLeft", "AltRight":
                isDown = Self.isModifierSideDown(keyName, flags: flags)
                guard focusGate.admitKey(keyCode, isDown: isDown) else { return }
            case "MetaLeft", "MetaRight":
                isDown = Self.isModifierSideDown(keyName, flags: flags)
                guard focusGate.admitKey(keyCode, isDown: isDown) else { return }
                if isDown {
                    pendingCommandKeyCode = keyCode
                    activeCommandKeyCode = nil
                    commandKeySentToRemote = false
                    pendingCommandWasUsed = false
                    return
                }

                // ⌘ alone, pressed and let go with nothing else: one tap of the target's
                // Windows/Super key, which opens the Start menu on Windows.
                if !commandKeySentToRemote, !pendingCommandWasUsed, kvmTapsWindowsKeyForCommand,
                   let pending = pendingCommandKeyCode {
                    bootKeys.operatorPressedKey()
                    sendKeyEvent(KeyEvent(keyCode: pending, isKeyDown: true, modifiers: [], timestamp: event.timestamp))
                    sendKeyEvent(KeyEvent(keyCode: pending, isKeyDown: false, modifiers: [], timestamp: event.timestamp))
                }

                if commandKeySentToRemote {
                    let keyEvent = KeyEvent(
                        keyCode: activeCommandKeyCode ?? keyCode,
                        isKeyDown: false,
                        modifiers: flags,
                        timestamp: event.timestamp
                    )
                    sendKeyEvent(keyEvent)
                }

                clearPendingCommandKey()
                return
            case "CapsLock":
                // macOS reports a lock *toggle*, one event per press, never the key's release.
                // Forwarding that as down-then-(next press)-up made the target toggle on every
                // other press. Each toggle here is a full press on the target.
                sendCapsLockTap(timestamp: event.timestamp)
                return
            default:
                return
            }

            let keyEvent = KeyEvent(
                keyCode: keyCode,
                isKeyDown: isDown,
                modifiers: flags,
                timestamp: event.timestamp
            )
            sendKeyEvent(keyEvent)

        default:
            break
        }
    }

    /// Device-dependent modifier bits (IOKit's `NX_DEVICE…KEYMASK`) in `modifierFlags.rawValue`,
    /// as (this side, other side). The device-independent flags (`.shift`, …) stay set while
    /// *either* side is down, so releasing Left Shift with Right Shift held read as a press and
    /// Left Shift stayed down on the target.
    private static let modifierSideMasks: [String: (family: NSEvent.ModifierFlags, mask: UInt, other: UInt)] = [
        "ControlLeft": (.control, 0x0001, 0x2000),
        "ControlRight": (.control, 0x2000, 0x0001),
        "ShiftLeft": (.shift, 0x0002, 0x0004),
        "ShiftRight": (.shift, 0x0004, 0x0002),
        "MetaLeft": (.command, 0x0008, 0x0010),
        "MetaRight": (.command, 0x0010, 0x0008),
        "AltLeft": (.option, 0x0020, 0x0040),
        "AltRight": (.option, 0x0040, 0x0020),
    ]

    /// The Mac key codes of the modifiers `resyncRemoteKeys` can press again.
    private static let modifierKeyCodes: [String: UInt16] = [
        "MetaLeft": 55, "MetaRight": 54,
        "ShiftLeft": 56, "ShiftRight": 60,
        "AltLeft": 58, "AltRight": 61,
        "ControlLeft": 59, "ControlRight": 62,
    ]

    static func isModifierSideDown(_ keyName: String, flags: NSEvent.ModifierFlags) -> Bool {
        guard let side = modifierSideMasks[keyName] else { return false }
        guard flags.contains(side.family) else { return false }
        let raw = flags.rawValue
        if raw & side.mask != 0 { return true }
        if raw & side.other != 0 { return false }
        // No side bits at all (some remappers and synthesized events): the family flag is all
        // there is to go on.
        return true
    }

    private func sendCapsLockTap(timestamp: TimeInterval = CACurrentMediaTime()) {
        let capsLockKeyCode: UInt16 = 57
        sendKeyEvent(KeyEvent(keyCode: capsLockKeyCode, isKeyDown: true, modifiers: [], timestamp: timestamp))
        sendKeyEvent(KeyEvent(keyCode: capsLockKeyCode, isKeyDown: false, modifiers: [], timestamp: timestamp))
    }

    /// Releases every key still held on the target. Runs when capture stops and when Overlook
    /// loses focus; the keys' real key-ups will go to whichever app is active instead.
    private func releaseRemoteHeldKeys() {
        let held = remoteHeldKeys
        remoteHeldKeys.removeAll()
        clearPendingCommandKey()
        suppressedKeyUps.removeAll()
        guard !held.isEmpty, let ws = glkvmWebSocketClient else { return }
        self.log.info(.hid, "Releasing keys held on the target: \(held.sorted().joined(separator: ", "))")
        enqueueHIDCommand(label: "release held keys") {
            for key in held {
                try await ws.sendHidKey(key: key, state: false)
            }
        }
    }

    /// Releases every mouse button still held on the target, when this window stops being key.
    private func releaseRemoteHeldButtons() {
        for button in remoteHeldButtons {
            sendMouseButtonEvent(MouseButtonEvent(
                button: button,
                isDown: false,
                position: CGPoint(x: -1, y: -1),
                timestamp: CACurrentMediaTime()
            ))
        }
    }

    /// Brings the target's Caps Lock into line with this Mac's, using the keyboard LED state
    /// kvmd reports. Runs when capture starts, when Overlook or this window comes forward, and when
    /// the first LED report arrives on a new socket — the moments a toggle may have happened unseen.
    /// Only while this window is key: the keyboard is another window's otherwise.
    private func syncRemoteCapsLock() {
        guard isKeyboardCaptureEnabled, NSApp.isActive, focusGate.isWindowKey, remoteCapsLockLEDIsLive, capsLockVerifyTask == nil,
              glkvmWebSocketClient != nil,
              let remote = remoteCapsLockLED else { return }
        let local = NSEvent.modifierFlags.contains(.capsLock)
        guard local != remote else { return }

        self.log.info(.hid, "Caps Lock is \(local ? "on" : "off") here but \(remote ? "on" : "off") on the target; toggling it")
        sendCapsLockTap()
        capsLockVerifyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled else { return }
            self.capsLockVerifyTask = nil
            if self.remoteCapsLockLED == remote {
                self.remoteCapsLockLEDIsLive = false
                self.log.notice(.hid, "Target's Caps Lock LED did not follow; not syncing Caps Lock on this connection")
            }
        }
    }

    /// Puts the target's keyboard in a known state when a new HID socket comes up. Whatever was
    /// held when the previous socket went away is cleared — after a drop its key-ups failed, and
    /// after a crash nothing sent them — and the modifiers physically held right now are pressed
    /// again. Caps Lock is handled separately, by `syncRemoteCapsLock` on the first LED report.
    private func resyncRemoteKeys(through ws: GLKVMClient.WebSocketClient) {
        var toPress: [String] = []
        // Only the key window's session presses what is physically held: in any other window
        // those keys belong to the console in front.
        if isKeyboardCaptureEnabled, NSApp.isActive, focusGate.isWindowKey {
            let flags = NSEvent.modifierFlags
            for (left, right) in [("ShiftLeft", "ShiftRight"), ("ControlLeft", "ControlRight"), ("AltLeft", "AltRight")] {
                guard let leftSide = Self.modifierSideMasks[left], flags.contains(leftSide.family) else { continue }
                let leftDown = flags.rawValue & leftSide.mask != 0
                let rightDown = flags.rawValue & leftSide.other != 0
                // No side bits at all: one of them is down, and which one rarely matters.
                if leftDown || !rightDown { toPress.append(left) }
                if rightDown { toPress.append(right) }
            }
            // Command is only on the target once it has been combined with another key; a
            // still-pending Command stays pending.
            if commandKeySentToRemote {
                if flags.contains(.command), let code = activeCommandKeyCode, let metaKey = glkvmKeyForMacKeyCode(code) {
                    toPress.append(metaKey)
                } else {
                    clearPendingCommandKey()
                }
            }
        } else {
            clearPendingCommandKey()
        }

        let pressAgain = toPress
        remoteHeldKeys = Set(pressAgain)
        remoteHeldButtons.removeAll()
        // Pressed without a key-down of their own, so their key-ups have to be let through.
        focusGate.notePressed(pressAgain.compactMap { Self.modifierKeyCodes[$0] })
        self.log.info(.hid, pressAgain.isEmpty
            ? "Cleared held keys on the target"
            : "Cleared held keys on the target; pressing again: \(pressAgain.joined(separator: ", "))")
        enqueueHIDCommand(label: "resync keyboard") {
            try await ws.releaseAllHIDInputs()
            for key in pressAgain {
                try await ws.sendHidKey(key: key, state: true)
            }
        }
    }

    private func resetRemoteKeyboardState() {
        remoteHeldKeys.removeAll()
        remoteHeldButtons.removeAll()
        remoteCapsLockLED = nil
        remoteCapsLockLEDIsLive = true
        capsLockVerifyTask?.cancel()
        capsLockVerifyTask = nil
    }

    private func prepareForLocalCommandShortcut() {
        if commandKeySentToRemote,
           let ws = glkvmWebSocketClient,
           let code = activeCommandKeyCode,
           let metaKey = glkvmKeyForMacKeyCode(code) {
            remoteHeldKeys.remove(metaKey)
            enqueueHIDCommand(label: "modifier release") {
                try await ws.sendHidKey(key: metaKey, state: false)
            }
        }

        pendingCommandKeyCode = activeCommandKeyCode ?? pendingCommandKeyCode
        activeCommandKeyCode = nil
        commandKeySentToRemote = false
        pendingCommandWasUsed = true
    }

    private func clearPendingCommandKey() {
        pendingCommandKeyCode = nil
        activeCommandKeyCode = nil
        commandKeySentToRemote = false
    }

    private func flushPendingCommandKeyIfNeeded(timestamp: TimeInterval, modifiers: NSEvent.ModifierFlags) {
        guard let pendingCommandKeyCode, commandKeySentToRemote == false else { return }
        activeCommandKeyCode = pendingCommandKeyCode
        self.pendingCommandKeyCode = nil
        commandKeySentToRemote = true

        let keyEvent = KeyEvent(
            keyCode: activeCommandKeyCode ?? pendingCommandKeyCode,
            isKeyDown: true,
            modifiers: modifiers,
            timestamp: timestamp
        )
        sendKeyEvent(keyEvent)
    }

    /// Types the Mac's clipboard on the target: from ⇧⌘V under keyboard capture, or from the Edit
    /// menu's Paste Clipboard to Target; `slowly` from ⌥⇧⌘V and Paste Slowly to Target. Starts
    /// once `after` (a HID command) has been sent, if given.
    func pasteClipboardToRemote(after: Task<Void, Never>? = nil, slowly: Bool = false) {
        guard glkvmClient != nil else { return }
        guard let text = readClipboardText() else { return }
        requestPaste(text, after: after, slowly: slowly)
    }

    /// Pastes `text`, or holds it as `pendingLargePaste` when it is past `largePasteThreshold`
    /// characters, until `confirmLargePaste` or `cancelLargePaste`.
    func requestPaste(_ text: String, after: Task<Void, Never>? = nil, slowly: Bool = false) {
        guard !isViewOnly, glkvmClient != nil else { return }
        let count = text.trimmingCharacters(in: .whitespacesAndNewlines).count
        if count > Self.largePasteThreshold {
            pendingLargePaste = PendingPaste(text: text, characterCount: count, after: after, slowly: slowly)
            return
        }
        pasteToRemote(text, after: after, slowly: slowly)
    }

    func confirmLargePaste() {
        guard let pending = pendingLargePaste else { return }
        pendingLargePaste = nil
        pasteToRemote(pending.text, after: pending.after, slowly: pending.slowly)
    }

    func cancelLargePaste() {
        pendingLargePaste = nil
    }

    /// Stops the paste being typed and any queued behind it, and the snippet being typed and any
    /// queued behind it.
    func stopPaste() {
        snippetRunner.cancelAll()
        remotePaste.cancelAll()
    }

    /// What a paste of `characters` costs in typing, at the device's fastest: kvmd waits 5 ms
    /// before each key event and a character takes at least two (down, up).
    static func typingTimeDescription(characters: Int) -> String {
        let seconds = Int((Double(characters) * 0.01).rounded(.up))
        if seconds < 60 { return "\(seconds) second\(seconds == 1 ? "" : "s")" }
        let minutes = Int((Double(seconds) / 60).rounded(.up))
        return "\(minutes) minute\(minutes == 1 ? "" : "s")"
    }

    /// Types `text` into the target, after any paste still under way and after `after`; slowly
    /// when `slowly` or when this KVM is set to always type slowly (`TypingPace`). Internal so
    /// tests can paste without going through the pasteboard.
    @discardableResult
    func pasteToRemote(_ text: String, after: Task<Void, Never>? = nil, slowly: Bool = false) -> Task<Void, Never>? {
        guard !isViewOnly, let client = glkvmClient else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let slow = TypingPace.isSlow(pastesSlowly: slowly, kvmAlwaysTypesSlowly: kvmAlwaysTypesSlowly)
        // Only a paste long enough to be asked about is long enough to look away from.
        let characterCount = trimmed.count
        let isLong = characterCount > Self.largePasteThreshold
        return remotePaste.enqueue(trimmed, to: client, log: log, after: after, slow: slow) { [weak self] outcome in
            // A paste the user stopped tells them nothing they don't know.
            guard isLong, !outcome.isStopped else { return }
            self?.notify?(.typing(.paste(characters: characterCount), outcome))
        }
    }

    // MARK: Typing slowly to this KVM

    /// The saved KVM this session is connected to, whose "Always type slowly to this KVM" is
    /// read at each paste and snippet; nil for none or one not saved. `ConsoleSession` keeps it
    /// in step with the connection.
    private var typingDeviceID: String?

    func setTypingDevice(id: String?, isSaved: Bool) {
        typingDeviceID = isSaved ? id : nil
    }

    /// Whether the connected KVM is set to always type slowly. Read each time, so a change in
    /// the Edit… sheet applies from the next paste.
    var kvmAlwaysTypesSlowly: Bool {
        typingDeviceID.map { slowTypingPreferences.alwaysTypesSlowly(deviceID: $0) } ?? false
    }

    /// Whether ⌘ pressed and let go alone taps the connected KVM's Windows key: on unless turned
    /// off for it in the Edit… sheet (and always on for a KVM that isn't saved). Read each time.
    var kvmTapsWindowsKeyForCommand: Bool {
        typingDeviceID.map { commandTapPreferences.tapsWindowsKey(deviceID: $0) } ?? true
    }

    private static let shiftKeys: Set<String> = ["ShiftLeft", "ShiftRight"]
    private static let optionKeys: Set<String> = ["AltLeft", "AltRight"]

    /// Lets go of `modifiers` (⇧, and ⌥ for ⌥⇧⌘V) on the target where they are held there, and
    /// returns the HID command doing it, or nil when there was nothing to let go. The physical
    /// keys' own releases still go out later; a second key-up for a key already up changes
    /// nothing on the target.
    private func releaseRemoteModifiers(_ modifiers: Set<String>) -> Task<Void, Never>? {
        let held = remoteHeldKeys.intersection(modifiers)
        guard !held.isEmpty, let ws = glkvmWebSocketClient else { return nil }
        remoteHeldKeys.subtract(held)
        let keys = held.sorted()
        return enqueueHIDCommand(label: "modifier release before paste") {
            for key in keys {
                try await ws.sendHidKey(key: key, state: false)
            }
        }
    }
    
    func sendClick(at location: CGPoint, in geometry: GeometryProxy, videoSize: CGSize? = nil) {
        let normalizedPosition = normalizePointInViewToVideo(
            pointInView: location,
            viewSize: geometry.size,
            videoSize: videoSize
        )
        
        let clickEvent = MouseButtonEvent(
            button: .left,
            isDown: true,
            position: normalizedPosition,
            timestamp: CACurrentMediaTime()
        )
        
        sendMouseButtonEvent(clickEvent)
        
        // Send release event after a short delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let releaseEvent = MouseButtonEvent(
                button: .left,
                isDown: false,
                position: normalizedPosition,
                timestamp: CACurrentMediaTime()
            )
            self.sendMouseButtonEvent(releaseEvent)
        }
    }
    
    // MARK: - Ctrl+Alt+Delete

    /// Keyboard › Send Ctrl+Alt+Delete: ControlLeft, AltLeft and Delete (the forward delete key,
    /// which Windows' secure attention sequence and BIOS reset handlers look for, not Backspace)
    /// go down in that order, are held for `ctrlAltDeleteHold`, and come up in reverse order.
    nonisolated static let ctrlAltDeleteKeyCodes: [UInt16] = [59, 58, 117]

    /// The presses of `keyCodes` in order, then their releases in reverse.
    nonisolated static func pressAndRelease(_ keyCodes: [UInt16]) -> [SentInput] {
        keyCodes.map { SentInput.key($0, isDown: true) } + keyCodes.reversed().map { SentInput.key($0, isDown: false) }
    }

    /// How long the three keys are held. Short, like a person's press; tests make it zero.
    var ctrlAltDeleteHold: Duration = .milliseconds(100)

    /// Whether Send Ctrl+Alt+Delete can be used: connected, and not view only.
    var canSendCtrlAltDelete: Bool {
        !isViewOnly && glkvmClient != nil
    }

    /// Sends Ctrl+Alt+Delete to the target over this session's HID path, in order with every other
    /// key: the presses now, the releases after the hold. Only ever from the operator's menu
    /// choice. A boot-key run in progress stops first, as for any key of the operator's own.
    /// Returns the release step, or nil when nothing was sent.
    @discardableResult
    func sendCtrlAltDelete() -> Task<Void, Never>? {
        sendChord(Self.ctrlAltDeleteKeyCodes, name: "Ctrl+Alt+Delete")
    }

    /// Keyboard › Send Alt+Tab: the left Option (Alt) and Tab, once. Switches to the window used
    /// last; a menu can't hold Alt for more.
    nonisolated static let altTabKeyCodes: [UInt16] = [58, 48]
    /// Keyboard › Send Windows Key: the left Command key, which the target gets as its left
    /// Windows (Super, Meta) key.
    nonisolated static let windowsKeyKeyCodes: [UInt16] = [55]
    /// Keyboard › Send Caps Lock: one press of Caps Lock, which turns it on or off on the target.
    nonisolated static let capsLockKeyCodes: [UInt16] = [57]

    @discardableResult
    func sendAltTab() -> Task<Void, Never>? {
        sendChord(Self.altTabKeyCodes, name: "Alt+Tab")
    }

    @discardableResult
    func sendWindowsKey() -> Task<Void, Never>? {
        sendChord(Self.windowsKeyKeyCodes, name: "the Windows key")
    }

    @discardableResult
    func sendCapsLock() -> Task<Void, Never>? {
        sendChord(Self.capsLockKeyCodes, name: "Caps Lock")
    }

    /// Sends `keyCodes` (Mac key codes) to the target over this session's HID path, in order with
    /// every other key: the presses now, in order, and the releases after the hold, in reverse.
    /// Only ever from the operator's menu choice. A boot-key run in progress stops first, as for
    /// any key of the operator's own. Returns the release step, or nil when nothing was sent.
    private func sendChord(_ keyCodes: [UInt16], name: String) -> Task<Void, Never>? {
        guard canSendCtrlAltDelete else { return nil }
        bootKeys.operatorPressedKey()
        log.notice(.hid, "Sending \(name)")
        let steps = Self.pressAndRelease(keyCodes)
        let presses = steps.prefix(keyCodes.count)
        let releases = steps.dropFirst(keyCodes.count)
        for step in presses {
            sendKey(step)
        }
        let hold = ctrlAltDeleteHold
        return Task { @MainActor [weak self] in
            if hold > .zero {
                try? await Task.sleep(for: hold)
            }
            // The releases go out whatever happened meanwhile (view only lets releases through),
            // so nothing is left held on the target.
            for step in releases {
                self?.sendKey(step)
            }
        }
    }

    // MARK: - The KVM's own shortcuts

    /// The shortcuts the KVM's web page has under Toolbox › Shortcut (`GLKVMSystemConfigShortcut`),
    /// for the Keyboard menu and the KVM panel's Input section. Read with the KVM's settings on
    /// connect, and again whenever the panel loads or saves them; empty while disconnected.
    @Published private(set) var kvmShortcuts: [GLKVMSystemConfigShortcut] = []

    /// The KVM's shortcuts as its settings list them, for the connected client only.
    func noteKVMShortcuts(_ shortcuts: [GLKVMSystemConfigShortcut], from client: GLKVMClient?) {
        guard let client, client === glkvmClient else { return }
        let usable = shortcuts.filter { !$0.keys.isEmpty }
        if usable != kvmShortcuts {
            kvmShortcuts = usable
        }
    }

    /// Sends one of the KVM's shortcuts: its keys, by kvmd's own names, pressed in order, held as
    /// Ctrl+Alt+Delete is, and released in reverse. Returns the release step, or nil when nothing
    /// was sent.
    @discardableResult
    func sendKVMShortcut(_ shortcut: GLKVMSystemConfigShortcut) -> Task<Void, Never>? {
        guard canSendCtrlAltDelete, !shortcut.keys.isEmpty else { return nil }
        bootKeys.operatorPressedKey()
        log.notice(.hid, "Sending the KVM's shortcut \(shortcut.label) (\(shortcut.keys.joined(separator: "+")))")
        for key in shortcut.keys {
            sendNamedKey(key, isDown: true)
        }
        let keys = shortcut.keys
        let hold = ctrlAltDeleteHold
        return Task { @MainActor [weak self] in
            if hold > .zero {
                try? await Task.sleep(for: hold)
            }
            for key in keys.reversed() {
                self?.sendNamedKey(key, isDown: false)
            }
        }
    }

    private func sendNamedKey(_ key: String, isDown: Bool) {
        if isViewOnly, isDown { return }
        sentInputObserver?(.namedKey(key, isDown: isDown))
        sendHIDKey(key, isDown: isDown)
    }

    // MARK: - Snippets

    /// How long a snippet's key or combination is held before it is released. Short, like a
    /// person's press; tests make it zero.
    var snippetKeyHold: Duration = .milliseconds(50)

    /// Whether Keyboard › Type Snippet can be used: connected, and not view only.
    var canTypeSnippet: Bool {
        !isViewOnly && glkvmClient != nil
    }

    /// Keyboard › Type Snippet: types the snippet on the target, after any snippet still being
    /// typed. Only ever from the operator's menu choice. A boot-key run in progress stops first,
    /// as for any key of the operator's own. Returns the run's task, or nil when nothing was sent.
    @discardableResult
    func typeSnippet(_ snippet: Snippet) -> Task<Void, Never>? {
        guard canTypeSnippet, case .success(let steps) = snippet.parsed, !steps.isEmpty else { return nil }
        bootKeys.operatorPressedKey()
        // The name and the number of steps only: a snippet's text is never logged.
        log.notice(.hid, "Typing snippet \"\(snippet.displayName)\" (\(steps.count) step\(steps.count == 1 ? "" : "s"))")
        let slowly = TypingPace.isSlow(snippetTypesSlowly: snippet.typesSlowly, kvmAlwaysTypesSlowly: kvmAlwaysTypesSlowly)
        let name = snippet.displayName
        return snippetRunner.enqueue(steps, name: name, typesSlowly: slowly, to: self, log: log) { [weak self] outcome in
            guard !outcome.isStopped else { return }
            self?.notify?(.typing(.snippet(name: name), outcome))
        }
    }

    /// A snippet's text, typed through `hid/print` like a paste and shown with the paste's
    /// progress, but not trimmed; with `slow=true` when `slowly`.
    func typeSnippetText(_ text: String, slowly: Bool) async -> Bool {
        guard !isViewOnly, let client = glkvmClient else { return false }
        let typing = remotePaste.enqueueTyping(text, to: client, log: log, slow: slowly)
        // A stopped run stops the text it is typing too, whoever stopped the run.
        return await withTaskCancellationHandler {
            await typing.value
        } onCancel: {
            typing.cancel()
        }
    }

    /// A snippet's key or combination: the presses in order, the hold, then the releases in
    /// reverse order, in line with every other key. Waits until the releases have gone out, so
    /// the snippet's next step comes after them.
    func pressSnippetKeys(_ keys: [String]) async -> Bool {
        guard !isViewOnly, glkvmWebSocketClient != nil, !keys.isEmpty else { return false }
        for key in keys {
            sendHIDKey(key, isDown: true)
        }
        let hold = snippetKeyHold
        if hold > .zero {
            try? await Task.sleep(for: hold)
        }
        // The releases go out whatever happened meanwhile (a stop cuts the hold short), so
        // nothing is left held on the target.
        var lastRelease: Task<Void, Never>?
        for key in keys.reversed() {
            lastRelease = sendHIDKey(key, isDown: false)
        }
        await lastRelease?.value
        return true
    }

    /// A snippet's pause; a stop cuts it short.
    func pauseSnippet(seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func sendKey(_ step: SentInput) {
        guard case .key(let keyCode, let isDown) = step else { return }
        sendKeyEvent(KeyEvent(keyCode: keyCode, isKeyDown: isDown, modifiers: [], timestamp: CACurrentMediaTime()))
    }

    /// One press or release of a boot key, from `bootKeys`.
    private func sendBootKey(_ key: BootKey, isDown: Bool) {
        sendKeyEvent(KeyEvent(
            keyCode: key.macKeyCode,
            isKeyDown: isDown,
            modifiers: [],
            timestamp: CACurrentMediaTime()
        ))
    }

    private func sendKeyEvent(_ event: KeyEvent) {
        // View only sends no presses, whatever asks; a release can still go out.
        if isViewOnly, event.isKeyDown { return }
        sentInputObserver?(.key(event.keyCode, isDown: event.isKeyDown))
        guard let key = glkvmKeyForMacKeyCode(event.keyCode) else { return }
        sendHIDKey(key, isDown: event.isKeyDown)
    }

    /// Presses or releases the key kvmd calls `key` over the HID socket, in order with every other
    /// HID command, and keeps `remoteHeldKeys` in step. Callers check view only first. Returns
    /// the queued command, or nil when there is no socket.
    @discardableResult
    private func sendHIDKey(_ key: String, isDown: Bool) -> Task<Void, Never>? {
        guard let ws = glkvmWebSocketClient else { return nil }
        if isDown {
            remoteHeldKeys.insert(key)
        } else {
            remoteHeldKeys.remove(key)
        }
        return enqueueHIDCommand(label: isDown ? "key down" : "key up") {
            try await ws.sendHidKey(key: key, state: isDown)
        }
    }
    
    private func sendMouseButtonEvent(_ event: MouseButtonEvent) {
        if isViewOnly, event.isDown { return }
        sentInputObserver?(.button(event.button, isDown: event.isDown))
        if event.isDown {
            remoteHeldButtons.insert(event.button)
        } else {
            remoteHeldButtons.remove(event.button)
        }
        guard let button = glkvmMouseButtonName(event.button),
              let ws = glkvmWebSocketClient else { return }
        let shouldMove = isGLKVMAbsoluteMouseMode && isNormalized(event.position)
        let absolutePoint = shouldMove ? glkvmAbsolutePoint(fromNormalized: event.position) : nil
        enqueueHIDCommand(label: event.isDown ? "mouse down" : "mouse up") {
            if let absolutePoint {
                try await ws.sendHidMouseMove(toX: absolutePoint.0, toY: absolutePoint.1)
            }
            try await ws.sendHidMouseButton(button: button, state: event.isDown)
        }
    }

    /// The wheel report the HID socket sends for a scroll event: each axis rounded to a whole
    /// step and clamped to the report's signed byte. The deltas are already in the target's
    /// direction (`targetScrollSteps`): positive X pans right, positive Y scrolls up.
    nonisolated static func glkvmWheelDeltas(deltaX: CGFloat, deltaY: CGFloat) -> (x: Int, y: Int) {
        func wheel(_ delta: CGFloat) -> Int {
            min(max(Int(delta.rounded()), -127), 127)
        }
        return (wheel(deltaX), wheel(deltaY))
    }

    /// Sends whole wheel steps in the target's direction (`targetScrollSteps`): positive X pans
    /// right and positive Y scrolls up, as in a USB HID mouse report.
    private func sendMouseScroll(deltaX: CGFloat, deltaY: CGFloat) {
        guard !isViewOnly else { return }
        sentInputObserver?(.scroll(deltaX: deltaX, deltaY: deltaY))
        guard let ws = glkvmWebSocketClient else { return }
        let (dx, dy) = Self.glkvmWheelDeltas(deltaX: deltaX, deltaY: deltaY)
        // A report that moves neither axis scrolls nothing; do not queue it.
        guard dx != 0 || dy != 0 else { return }
        enqueueHIDCommand(label: "mouse wheel") {
            try await ws.sendHidMouseWheel(deltaX: dx, deltaY: dy)
        }
    }
    
    func sendKeyCombination(_ keys: [UInt16], modifiers: NSEvent.ModifierFlags) {
        for keyCode in keys {
            let keyDownEvent = KeyEvent(
                keyCode: keyCode,
                isKeyDown: true,
                modifiers: modifiers,
                timestamp: CACurrentMediaTime()
            )
            sendKeyEvent(keyDownEvent)
        }
        
        // Send key up events after a short delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            for keyCode in keys.reversed() {
                let keyUpEvent = KeyEvent(
                    keyCode: keyCode,
                    isKeyDown: false,
                    modifiers: modifiers,
                    timestamp: CACurrentMediaTime()
                )
                self.sendKeyEvent(keyUpEvent)
            }
        }
    }
    
    func sendText(_ text: String) {
        for character in text {
            let keyCode = self.keyCodeForCharacter(character)
            let keyEvent = KeyEvent(
                keyCode: keyCode,
                isKeyDown: true,
                modifiers: [],
                timestamp: CACurrentMediaTime()
            )
            sendKeyEvent(keyEvent)
            
            // Send key up event
            let keyUpEvent = KeyEvent(
                keyCode: keyCode,
                isKeyDown: false,
                modifiers: [],
                timestamp: CACurrentMediaTime()
            )
            sendKeyEvent(keyUpEvent)
        }
    }
    
    func keyCodeForCharacter(_ character: Character) -> UInt16 {
        // Basic mapping for common characters
        // In a real implementation, you'd want a more comprehensive mapping
        switch character {
        case "a": return 0
        case "b": return 11
        case "c": return 8
        case "d": return 2
        case "e": return 14
        case "f": return 3
        case "g": return 5
        case "h": return 4
        case "i": return 34
        case "j": return 38
        case "k": return 40
        case "l": return 37
        case "m": return 46
        case "n": return 45
        case "o": return 31
        case "p": return 35
        case "q": return 12
        case "r": return 15
        case "s": return 1
        case "t": return 17
        case "u": return 32
        case "v": return 9
        case "w": return 13
        case "x": return 7
        case "y": return 16
        case "z": return 6
        case " ": return 49
        case "\n": return 36
        case ",": return 43
        case ".": return 47
        case "/": return 44
        case ";": return 41
        case "'": return 39
        case "[": return 33
        case "]": return 30
        case "\\": return 42
        case "`": return 50
        case "-": return 27
        case "=": return 24
        default: return 0
        }
    }
    
    deinit {
        if let monitor = keyEventMonitor {
            NSEvent.removeMonitor(monitor)
            keyEventMonitor = nil
        }

        if let monitor = mouseEventMonitor {
            NSEvent.removeMonitor(monitor)
            mouseEventMonitor = nil
        }

        mouseModeRefreshTask?.cancel()
        mouseModeRefreshTask = nil

        for observer in pointerLockObservers + keyboardFocusObservers + windowObservers + menuObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        deviceEventTask?.cancel()
        capsLockVerifyTask?.cancel()
        deviceMouseModeRefreshDebounce?.cancel()

        // isCursorHidden is a plain stored Bool that mirrors the lock state (set in lockPointer,
        // cleared in unlockPointer); the @Published lock flag is not accessible from deinit.
        if isCursorHidden {
            Task { @MainActor in
                NSCursor.unhide()
                _ = CGAssociateMouseAndMouseCursorPosition(1)
            }
        }
    }

    private func reconnectGLKVMWebSocketIfNeeded() async {
        guard opensHIDSocket, let client = glkvmClient else { return }

        let existing = glkvmWebSocketClient
        let connected = await existing?.isConnected ?? false
        let connecting = await existing?.isConnecting ?? false
        guard !connected, !connecting else { return }
        // The state checks suspended; make sure nobody swapped the client or the socket meanwhile,
        // and install the replacement before closing the old one so no second caller can race in.
        guard !Task.isCancelled, glkvmClient === client, glkvmWebSocketClient === existing else { return }

        // stream=1: kvmd runs the video streamer only while a socket that asks for the stream is
        // open, and in WebRTC mode this socket is the one that keeps it running.
        let ws = try? client.makeWebSocketClient(stream: true)
        glkvmWebSocketClient = ws
        await ws?.connect()  // now `isConnecting`, so a concurrent caller backs off
        await existing?.disconnect()
        if let ws {
            startDeviceEventListener(ws)
            // While retrying, the link stays "reconnecting" rather than logging every try.
            publishHIDLink(hidReconnectTask == nil ? .connecting : .reconnecting)
        } else {
            publishHIDLink(.disconnected)
        }
        refreshMouseModeFromDevice()
    }

    /// Runs `operation` after every previously queued HID command. A failure schedules a socket
    /// reconnect; the command itself is not retried (input is time-sensitive). Returns the queued
    /// task so a caller can wait for it, or nil if input is no longer accepted.
    @discardableResult
    private func enqueueHIDCommand(
        label: String,
        operation: @escaping @Sendable () async throws -> Void
    ) -> Task<Void, Never>? {
        guard acceptsHIDCommands else { return nil }
        let predecessor = hidCommandTail
        hidQueueDepth += 1
        // Taken now: the line is still worth logging if the manager is gone by the time it fails.
        let log = self.log
        let task = Task { [weak self] in
            defer { self?.hidQueueDepth -= 1 }
            await predecessor?.value
            guard !Task.isCancelled else { return }
            do {
                try await operation()
            } catch {
                log.warning(.hid, "HID \(label) failed: \(error.localizedDescription)")
                self?.scheduleHIDReconnect(afterFailedInput: true)
            }
        }
        hidCommandTail = task
        return task
    }

    /// Tries the HID socket again until one opens: the schedule's quick rounds first, then every
    /// `slowInterval` for as long as the session is connected, so the socket comes back by itself
    /// after a kvmd or nginx restart of any length. (It used to give up after the quick rounds
    /// and wait for a keystroke, which was lost.) The first event on a new socket ends the tries
    /// (`startDeviceEventListener`); a disconnect or teardown cancels them. A failed input
    /// while retrying slowly starts again with the quick rounds: someone is typing.
    private func scheduleHIDReconnect(afterFailedInput: Bool = false) {
        guard acceptsHIDCommands, glkvmClient != nil else { return }
        if afterFailedInput, isRetryingHIDSlowly, let slow = hidReconnectTask {
            slow.cancel()
            hidReconnectTask = nil
        }
        guard hidReconnectTask == nil else { return }
        if !isRetryingHIDSlowly {
            self.log.warning(.hid, "HID socket dropped; starting reconnect")
        }
        publishHIDLink(.reconnecting)
        let schedule = hidReconnectSchedule
        hidReconnectTask = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                let delay = schedule.delay(beforeAttempt: attempt)
                if attempt == schedule.quickAttempts, let self, !self.isRetryingHIDSlowly {
                    self.isRetryingHIDSlowly = true
                    self.log.warning(
                        .hid,
                        "HID socket still down after \(attempt) tries; trying every \(HIDReconnectSchedule.describe(delay)) while connected"
                    )
                }
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                guard let self, self.acceptsHIDCommands, self.glkvmClient != nil else {
                    // Nobody cancelled these tries, so they are still the current ones.
                    self?.hidReconnectTask = nil
                    return
                }
                await self.reconnectGLKVMWebSocketIfNeeded()
                attempt += 1
            }
        }
    }

    /// The socket the tries were for has opened: they end here, and a long outage gets its
    /// closing log line.
    private func hidSocketOpened() {
        hidReconnectTask?.cancel()
        hidReconnectTask = nil
        if isRetryingHIDSlowly {
            isRetryingHIDSlowly = false
            log.notice(.hid, "HID socket is back")
        }
    }

    /// Before a reconnect starts the video: makes sure the HID socket is up, and waits up to
    /// `timeout` for a new one to open. kvmd runs the video streamer only while a socket that
    /// asks for the stream is open, and in WebRTC mode that socket is this one, so a video
    /// reconnect over a dead socket ends at "Video stream stalled". A socket that is connected,
    /// or still connecting, is left alone. A dead one is replaced at once, and the tries that
    /// follow a drop start again from their quick rounds. Returns whether a socket is open (or
    /// connecting, for one left alone). Internal so tests can call it; the session runs it
    /// through `WebRTCManager.prepareReconnect`.
    @discardableResult
    func ensureHIDSocket(timeout: Duration) async -> Bool {
        guard acceptsHIDCommands, opensHIDSocket, let client = glkvmClient else { return false }
        if let existing = glkvmWebSocketClient {
            let connected = await existing.isConnected
            let connecting = await existing.isConnecting
            if connected || connecting { return true }
        }
        guard glkvmClient === client else { return false }
        hidReconnectTask?.cancel()
        hidReconnectTask = nil
        log.notice(.hid, "HID socket is down; opening a new one before the video reconnects")
        await reconnectGLKVMWebSocketIfNeeded()
        guard let ws = glkvmWebSocketClient else { return false }
        let opened = await ws.waitUntilOpen(timeout: timeout)
        if !opened {
            log.warning(.hid, "HID socket did not open within \(HIDReconnectSchedule.describe(timeout)); reconnecting the video anyway")
        }
        return opened
    }

    /// When the HID socket is tried again after it drops.
    struct HIDReconnectSchedule: Sendable {
        /// One round of quick tries, the delay before each.
        var round: [Duration]
        /// How many quick rounds before slowing down.
        var quickRounds: Int
        /// Between tries after that.
        var slowInterval: Duration

        /// Four tries in under 4 s, three times over (about 11 s), covers a Wi-Fi hiccup or a
        /// device slow to take the socket back. Past that the device is down or restarting, and
        /// a try every 5 s finds it soon after it is back without hammering it.
        static let standard = HIDReconnectSchedule(
            round: [.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2)],
            quickRounds: 3,
            slowInterval: .seconds(5)
        )

        var quickAttempts: Int { round.count * quickRounds }

        func delay(beforeAttempt attempt: Int) -> Duration {
            guard attempt < quickAttempts, !round.isEmpty else { return slowInterval }
            return round[attempt % round.count]
        }

        /// "5 s", "250 ms".
        static func describe(_ duration: Duration) -> String {
            let ms = Int((duration / .milliseconds(1)).rounded())
            return ms % 1000 == 0 ? "\(ms / 1000) s" : "\(ms) ms"
        }
    }

    // MARK: - Pointer lock (relative mouse mode)

    /// Captures the pointer: the hardware cursor is frozen in place and hidden while movement
    /// deltas keep flowing to the remote. Requires relative mode, mouse capture, and this session's
    /// own window being key — not merely some window of the app.
    @discardableResult
    func lockPointer() -> Bool {
        guard !isPointerLocked, isMouseCaptureEnabled, isRelativeMouseMode else { return false }
        guard NSApp.isActive, focusGate.isWindowKey, let window, window.isKeyWindow else { return false }

        relativeResidual = .zero
        pendingRelativeMouseMove = nil
        pointerRelease.reset()

        _ = CGAssociateMouseAndMouseCursorPosition(0)
        if !isCursorHidden {
            NSCursor.hide()
            isCursorHidden = true
        }

        if let monitor = mouseEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        mouseEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .flagsChanged, .keyDown]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handlePointerLockEvent(event)
        }

        // Observers run on the main queue; unlock synchronously so the cursor is restored before
        // the app has fully left the foreground.
        let center = NotificationCenter.default
        pointerLockObservers = [
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.unlockPointer()
                }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.unlockPointer()
                }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.unlockPointer()
                }
            },
        ]

        isPointerLocked = true
        return true
    }

    /// Releases a captured pointer and restores the cursor where it was. Safe to call when unlocked.
    func unlockPointer() {
        captureClickButton = nil
        guard isPointerLocked else { return }
        isPointerLocked = false

        // A button still held on the remote would otherwise stay down: its release arrives after
        // unlock and is dropped by handleVideoMouseButton.
        for button in heldRelativeButtons {
            sendMouseButtonEvent(MouseButtonEvent(
                button: button,
                isDown: false,
                position: CGPoint(x: -1, y: -1),
                timestamp: CACurrentMediaTime()
            ))
        }
        heldRelativeButtons.removeAll()

        if let monitor = mouseEventMonitor {
            NSEvent.removeMonitor(monitor)
            mouseEventMonitor = nil
        }
        for observer in pointerLockObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        pointerLockObservers.removeAll()

        _ = CGAssociateMouseAndMouseCursorPosition(1)
        if isCursorHidden {
            NSCursor.unhide()
            isCursorHidden = false
        }
        relativeResidual = .zero
    }

    /// Both key monitors report modifier changes here, so the same change can arrive twice;
    /// `PointerReleaseChord` ignores a report that changes nothing.
    private func releasePointerLockIfChordCompleted(_ flags: NSEvent.ModifierFlags) {
        guard pointerRelease.modifiersChanged(flags) else { return }
        pointerReleaseChordObserver?()
        if isPointerLocked {
            unlockPointer()
        }
    }

    private func handlePointerLockEvent(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .flagsChanged:
            releasePointerLockIfChordCompleted(event.modifierFlags)
            return event
        case .keyDown:
            pointerRelease.otherInputPressed()
            return event
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            guard isPointerLocked, isMouseCaptureEnabled, focusGate.admitsPointerMotion else { return event }
            handleLockedPointerMove(event)
            return nil
        default:
            return event
        }
    }

    private func handleLockedPointerMove(_ event: NSEvent) {
        // NSEvent deltas for mouse-moved / dragged events are in display space (y grows downward),
        // which is also the HID relative-report convention, so no axis flip is applied.
        let sensitivity = CGFloat(relativeSensitivity)

        if useUnacceleratedRelativeInput, let counts = unacceleratedMovement(of: event) {
            // Raw counts go out as counts — no view-to-remote scaling, which only makes sense for
            // on-screen distances. At 1.00× the target sees what a directly attached mouse would
            // send and applies its own pointer settings once.
            accumulateRelativeDelta(CGSize(width: counts.width * sensitivity, height: counts.height * sensitivity))
            return
        }

        let scale = relativeDeltaScale * sensitivity
        accumulateRelativeDelta(CGSize(width: event.deltaX * scale, height: event.deltaY * scale))
    }

    /// The event's unaccelerated pointer movement in device counts, or nil when it should not be
    /// used: macOS reports no accelerated motion (an idle trackpad emits raw sensor residual with a
    /// zero delta — the dead-zone rule Firefox applies), or the system left the fields empty
    /// (synthesized events, some devices), in which case the caller falls back to accelerated
    /// deltas. Read as doubles: the fields carry fractional movement, and an integer read would
    /// drop slow movement entirely.
    private func unacceleratedMovement(of event: NSEvent) -> CGSize? {
        guard event.deltaX != 0 || event.deltaY != 0, let cgEvent = event.cgEvent else { return nil }
        let rawX = cgEvent.getDoubleValueField(.eventUnacceleratedPointerMovementX)
        let rawY = cgEvent.getDoubleValueField(.eventUnacceleratedPointerMovementY)
        guard rawX.isFinite, rawY.isFinite, rawX != 0 || rawY != 0 else { return nil }
        return CGSize(width: rawX, height: rawY)
    }

    /// Refreshes the remote-pixels-per-point scale used by accelerated relative input. The video
    /// surface calls this on size changes because its mouse-move path is silent while the pointer
    /// is locked (the lock monitor swallows those events).
    func updateRelativeDeltaScale(viewSize: CGSize, videoSize: CGSize?) {
        relativeDeltaScale = computeRelativeDeltaScale(viewSize: viewSize, videoSize: videoSize)
    }

    /// Remote pixels per view point for the letterboxed video, so a captured pointer travels the
    /// same on-screen distance the local cursor would have.
    func computeRelativeDeltaScale(viewSize: CGSize, videoSize: CGSize?) -> CGFloat {
        guard viewSize.width > 0, viewSize.height > 0,
              let videoSize, videoSize.width > 0, videoSize.height > 0 else { return 1.0 }
        let content = videoContentRect(viewSize: viewSize, videoSize: videoSize)
        guard content.width > 0 else { return 1.0 }
        return videoSize.width / content.width
    }

    // MARK: - Device events

    private func startDeviceEventListener(_ ws: GLKVMClient.WebSocketClient) {
        deviceEventTask?.cancel()
        // The new socket opens with kvmd's full state; take the LED state fresh from it.
        remoteCapsLockLED = nil
        capsLockVerifyTask?.cancel()
        capsLockVerifyTask = nil
        deviceEventTask = Task { @MainActor [weak self] in
            var isFirstEvent = true
            for await event in ws.events {
                if Task.isCancelled { break }
                guard let self else { return }
                if isFirstEvent {
                    // The device answered: the socket is up. (kvmd sends its full state on open.)
                    isFirstEvent = false
                    self.publishHIDLink(.connected)
                    if self.glkvmWebSocketClient === ws {
                        self.hidSocketOpened()
                        self.resyncRemoteKeys(through: ws)
                        self.wakeTargetDisplayIfWanted(through: ws)
                    }
                }
                self.handleDeviceEvent(event)
            }
            // The stream ends when the socket drops (receive error, or the ping loop noticing a
            // dead connection). Only the current socket's listener may react; a replaced socket's
            // listener ends too, and must not touch its successor.
            guard !Task.isCancelled, let self, self.glkvmWebSocketClient === ws else { return }
            // A socket opened by the tries that failed: they go on by themselves, and the link
            // stays "reconnecting".
            guard self.hidReconnectTask == nil else { return }
            self.publishHIDLink(.disconnected)
            self.scheduleHIDReconnect()
        }
    }

    // MARK: - Waking the target's display

    /// With Settings › General › "Wake the target's display when connecting" on, sends one Shift
    /// tap (ShiftLeft down, then up) when a HID socket comes up: on each connect, and on each
    /// automatic reconnect of the socket. One tap per socket, through this session's own socket
    /// and HID queue, after the keyboard resync. Skipped when the device's Keyboard Control is
    /// off, and when Shift is already held on the target (a key is already reaching it).
    private func wakeTargetDisplayIfWanted(through ws: GLKVMClient.WebSocketClient) {
        // View only sends the target nothing, Shift included.
        guard connectionPreferences.wakeDisplayOnConnect, !isViewOnly,
              let client = glkvmClient else { return }
        displayWakeTask?.cancel()
        displayWakeTask = Task { @MainActor [weak self] in
            // A config that cannot be read does not stop it: typing is not stopped either.
            let keyboardControl = (try? await client.getSystemConfig())?.keyboardControl
            guard let self, !Task.isCancelled,
                  self.glkvmClient === client, self.glkvmWebSocketClient === ws, !self.isViewOnly else { return }
            self.displayWakeTask = nil
            if keyboardControl == false {
                self.log.info(.hid, "Not waking the target's display: Keyboard Control is off on the device")
                return
            }
            guard self.remoteHeldKeys.isDisjoint(with: ["ShiftLeft", "ShiftRight"]) else { return }
            let log = self.log
            self.enqueueHIDCommand(label: "display wake") {
                try await ws.sendHidKey(key: "ShiftLeft", state: true)
                try await ws.sendHidKey(key: "ShiftLeft", state: false)
                log.info(.hid, "Woke the target's display (sent Shift)")
            }
        }
    }

    private func cancelDisplayWake() {
        displayWakeTask?.cancel()
        displayWakeTask = nil
    }

    /// Events kvmd pushes over the HID socket. Besides the pong that answers our ping, the ones
    /// used here are the full/partial state of the `hid` and `streamer` subsystems, which arrive
    /// once on connect and then whenever something in them changes.
    /// Internal so tests can hand it events without a socket.
    func handleDeviceEvent(_ event: GLKVMWebSocketEvent) {
        switch event.eventType {
        case "pong":
            telemetry?.update { snapshot in
                if let roundTripMs = event.roundTripMs {
                    snapshot.hidRoundTripMs = roundTripMs
                }
                snapshot.hidQueueDepth = hidQueueDepth
            }
        case "hid", "hid_state":
            applyDeviceHIDState(event.event)
        case "streamer":
            applyDeviceStreamerState(event.event)
        default:
            break
        }
    }

    /// `hid` event: `mouse.absolute` is the mode the device's HID gadget is actually in;
    /// `connected` is its USB link to the target.
    private func applyDeviceHIDState(_ state: JSONValue?) {
        guard let state else { return }
        if let absolute = state["mouse"]?["absolute"]?.boolValue {
            deviceReportedAbsoluteMouse = absolute
            setGLKVMAbsoluteMouseMode(absolute)
        } else if deviceMouseModeRefreshDebounce == nil {
            // Older firmware: the event says the HID state changed but not which mode it is in.
            // Re-read the config, debounced so a burst costs one request.
            deviceMouseModeRefreshDebounce = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                self.deviceMouseModeRefreshDebounce = nil
                self.refreshMouseModeFromDevice()
            }
        }
        if let usbConnected = state["connected"]?.boolValue {
            telemetry?.update { $0.hidUSBConnected = usbConnected }
        }
        if let jiggler = GLKVMJigglerState(hidState: state) {
            applyDeviceJigglerState(jiggler)
        }
        // `keyboard.leds` is the LED state the target's OS last set on the HID gadget.
        if let caps = state["keyboard"]?["leds"]?["caps"]?.boolValue {
            let isFirstReport = remoteCapsLockLED == nil
            remoteCapsLockLED = caps
            if isFirstReport {
                syncRemoteCapsLock()
            }
        }
    }

    /// `streamer` event: partial — only the keys that changed are present. `streamer` carries the
    /// capture pipeline's own state (ustreamer's `/state`); its `source` is the HDMI input. A key
    /// the event leaves out keeps the value it had; only `streamer: null` (the pipeline is not
    /// running) clears them. Online/offline and resolution changes are logged once each, and the
    /// source's state goes to the stream, which keeps a session whose target has no signal.
    private func applyDeviceStreamerState(_ state: JSONValue?) {
        guard let state, let streamer = state["streamer"], let telemetry else { return }
        let before = telemetry.snapshot
        telemetry.update { snapshot in
            if streamer.isNull {
                snapshot.hdmiOnline = nil
                snapshot.hdmiResolution = nil
                snapshot.hdmiCapturedFps = nil
                snapshot.hdmiDesiredFps = nil
                return
            }
            guard let source = streamer["source"], !source.isNull else { return }
            if let online = source["online"]?.boolValue {
                snapshot.hdmiOnline = online
            }
            if let resolution = source["resolution"] {
                snapshot.hdmiResolution = TargetSourceState.resolution(resolution)
            }
            if let capturedFps = source["captured_fps"] {
                snapshot.hdmiCapturedFps = capturedFps.intValue
            }
            if let desiredFps = source["desired_fps"] {
                snapshot.hdmiDesiredFps = desiredFps.intValue
            }
        }
        let after = telemetry.snapshot
        logHDMIChange(from: before, to: after)
        if after.hdmiOnline != before.hdmiOnline, let online = after.hdmiOnline {
            webRTCManager?.noteTargetSourceReport(online: online, origin: "pushed", resolution: after.hdmiResolution)
        }
    }

    /// One line per change of the HDMI input's state; a push that repeats what is known logs
    /// nothing.
    private func logHDMIChange(from before: StreamTelemetry, to after: StreamTelemetry) {
        let resolution = after.hdmiResolution.map { " at \($0)" } ?? ""
        if after.hdmiOnline != before.hdmiOnline {
            switch after.hdmiOnline {
            case true?:
                self.log.notice(.device, "Target HDMI signal online\(resolution)")
            case false?:
                self.log.warning(.device, "Target HDMI signal lost (source offline)")
            case nil:
                self.log.info(.device, "Target HDMI state unknown: the KVM's capture pipeline stopped")
            }
            return
        }
        if after.hdmiOnline == true,
           let old = before.hdmiResolution, let new = after.hdmiResolution, old != new {
            self.log.notice(.device, "Target HDMI resolution changed: \(old) → \(new)")
        }
    }

    private func isNormalized(_ point: CGPoint) -> Bool {
        point.x >= 0 && point.x <= 1 && point.y >= 0 && point.y <= 1
    }

    func glkvmAbsolutePoint(fromNormalized point: CGPoint) -> (Int, Int) {
        let clampedX = max(0, min(1, point.x))
        let clampedY = max(0, min(1, point.y))
        let maxAxis = 32767.0

        let signedX = (clampedX * 2.0 - 1.0) * maxAxis
        let signedY = (clampedY * 2.0 - 1.0) * maxAxis

        return (Int(signedX.rounded()), Int(signedY.rounded()))
    }

    func normalizePointInViewToVideo(pointInView: CGPoint, viewSize: CGSize, videoSize: CGSize?) -> CGPoint {
        guard viewSize.width > 0, viewSize.height > 0 else {
            return .zero
        }

        guard let videoSize, videoSize.width > 0, videoSize.height > 0 else {
            let clampedX = max(0, min(1, pointInView.x / viewSize.width))
            let clampedY = max(0, min(1, pointInView.y / viewSize.height))
            return CGPoint(x: clampedX, y: clampedY)
        }

        let contentRect = videoContentRect(viewSize: viewSize, videoSize: videoSize)

        let clampedX = max(contentRect.minX, min(contentRect.maxX, pointInView.x))
        let clampedY = max(contentRect.minY, min(contentRect.maxY, pointInView.y))

        let normalizedX = (clampedX - contentRect.minX) / contentRect.width
        let normalizedY = (clampedY - contentRect.minY) / contentRect.height

        return CGPoint(x: max(0, min(1, normalizedX)), y: max(0, min(1, normalizedY)))
    }

    /// How the video surface places the picture: scaled to fit, or at exact scale for a Fit this
    /// Mac size. The surface sets it; the mouse maps through the same rect the picture is drawn in.
    var videoPlacement: VideoPlacement = .fit

    /// The rect the video occupies inside a view of `viewSize`: letterboxed, or at exact scale.
    func videoContentRect(viewSize: CGSize, videoSize: CGSize) -> CGRect {
        VideoSelectionGeometry.contentRect(viewSize: viewSize, videoSize: videoSize, placement: videoPlacement)
    }

    private func glkvmMouseButtonName(_ button: MouseButton) -> String? {
        switch button {
        case .left:
            return "left"
        case .right:
            return "right"
        case .middle:
            return "middle"
        }
    }

    /// The kvmd key name (a Web `KeyboardEvent.code`) for a Mac virtual key code, for the keyboard
    /// that was typed on last.
    func glkvmKeyForMacKeyCode(_ keyCode: UInt16) -> String? {
        Self.glkvmKey(forMacKeyCode: keyCode, isISOKeyboard: Self.lastKeyboardIsISO())
    }

    /// Whether the keyboard macOS saw last is an ISO one (the type macOS asked about, or was told,
    /// when it was first plugged in).
    nonisolated static func lastKeyboardIsISO() -> Bool {
        KBGetLayoutType(Int16(LMGetKbdType())) == PhysicalKeyboardLayoutType(kKeyboardISO)
    }

    /// The kvmd key name for a Mac virtual key code, or nil for a key kvmd has no name for.
    ///
    /// The names are kvmd's `WEB_TO_EVDEV` keys (`kvmd/keyboard/mappings.py`), which are Web
    /// `KeyboardEvent.code` values; a name kvmd does not know is dropped by the device.
    ///
    /// On an ISO keyboard macOS swaps two codes: the key left of 1 (§ on Apple's ISO layouts)
    /// arrives as `kVK_ISO_Section` and the key between left Shift and Z as `kVK_ANSI_Grave`.
    /// They are swapped back here, as browsers do for `KeyboardEvent.code`, so the target gets
    /// the key at the same position: `Backquote` for the one left of 1, `IntlBackslash` for the
    /// extra one by Shift.
    nonisolated static func glkvmKey(forMacKeyCode keyCode: UInt16, isISOKeyboard: Bool) -> String? {
        var keyCode = keyCode
        if isISOKeyboard {
            if keyCode == 10 {
                keyCode = 50
            } else if keyCode == 50 {
                keyCode = 10
            }
        }

        switch keyCode {
        case 0: return "KeyA"
        case 11: return "KeyB"
        case 8: return "KeyC"
        case 2: return "KeyD"
        case 14: return "KeyE"
        case 3: return "KeyF"
        case 5: return "KeyG"
        case 4: return "KeyH"
        case 34: return "KeyI"
        case 38: return "KeyJ"
        case 40: return "KeyK"
        case 37: return "KeyL"
        case 46: return "KeyM"
        case 45: return "KeyN"
        case 31: return "KeyO"
        case 35: return "KeyP"
        case 12: return "KeyQ"
        case 15: return "KeyR"
        case 1: return "KeyS"
        case 17: return "KeyT"
        case 32: return "KeyU"
        case 9: return "KeyV"
        case 13: return "KeyW"
        case 7: return "KeyX"
        case 16: return "KeyY"
        case 6: return "KeyZ"

        case 18: return "Digit1"
        case 19: return "Digit2"
        case 20: return "Digit3"
        case 21: return "Digit4"
        case 23: return "Digit5"
        case 22: return "Digit6"
        case 26: return "Digit7"
        case 28: return "Digit8"
        case 25: return "Digit9"
        case 29: return "Digit0"

        case 50: return "Backquote"
        case 27: return "Minus"
        case 24: return "Equal"
        case 33: return "BracketLeft"
        case 30: return "BracketRight"
        case 41: return "Semicolon"
        case 39: return "Quote"
        case 42: return "Backslash"
        case 43: return "Comma"
        case 47: return "Period"
        case 44: return "Slash"
        // kVK_ISO_Section: the extra ISO key (see above for the swap on ISO keyboards).
        case 10: return "IntlBackslash"
        // JIS: ¥ left of Backspace, and _ / ろ left of right Shift.
        case 93: return "IntlYen"
        case 94: return "IntlRo"

        case 49: return "Space"
        case 48: return "Tab"
        case 36: return "Enter"
        case 51: return "Backspace"
        case 53: return "Escape"

        case 82: return "Numpad0"
        case 83: return "Numpad1"
        case 84: return "Numpad2"
        case 85: return "Numpad3"
        case 86: return "Numpad4"
        case 87: return "Numpad5"
        case 88: return "Numpad6"
        case 89: return "Numpad7"
        case 91: return "Numpad8"
        case 92: return "Numpad9"
        case 65: return "NumpadDecimal"
        case 67: return "NumpadMultiply"
        case 69: return "NumpadAdd"
        case 78: return "NumpadSubtract"
        case 75: return "NumpadDivide"
        case 76: return "NumpadEnter"
        // kvmd has no NumpadEqual and drops it; Equal types the same "=".
        case 81: return "Equal"

        // kVK_Help sits where a PC keyboard has Insert, and browsers report it as Insert;
        // kvmd has no "Help".
        case 114: return "Insert"

        case 115: return "Home"
        case 119: return "End"
        case 116: return "PageUp"
        case 121: return "PageDown"
        case 117: return "Delete"

        case 123: return "ArrowLeft"
        case 124: return "ArrowRight"
        case 125: return "ArrowDown"
        case 126: return "ArrowUp"

        case 55: return "MetaLeft"
        case 54: return "MetaRight"
        case 56: return "ShiftLeft"
        case 60: return "ShiftRight"
        case 58: return "AltLeft"
        case 61: return "AltRight"
        case 59: return "ControlLeft"
        case 62: return "ControlRight"
        case 57: return "CapsLock"

        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"

        case 105: return "F13"
        case 107: return "F14"
        case 113: return "F15"
        case 106: return "F16"
        case 64: return "F17"
        case 79: return "F18"
        case 80: return "F19"
        case 90: return "F20"

        default:
            return nil
        }
    }

    private static func sendRelativeMouseMove(_ move: PendingRelativeMouseMove, through ws: GLKVMClient.WebSocketClient) async throws {
        var remainingX = move.deltaX
        var remainingY = move.deltaY

        while remainingX != 0 || remainingY != 0 {
            let dx = clampInt(remainingX, min: -127, max: 127)
            let dy = clampInt(remainingY, min: -127, max: 127)
            try await ws.sendHidMouseRelative(deltaX: dx, deltaY: dy)
            remainingX -= dx
            remainingY -= dy
        }
    }

    private static func clampInt(_ value: Int, min: Int, max: Int) -> Int {
        if value < min { return min }
        if value > max { return max }
        return value
    }
}

// MARK: - Input Event Types
struct KeyEvent {
    let keyCode: UInt16
    let isKeyDown: Bool
    let modifiers: NSEvent.ModifierFlags
    let timestamp: CFTimeInterval
}

struct MouseButtonEvent {
    let button: MouseButton
    let isDown: Bool
    let position: CGPoint
    let timestamp: CFTimeInterval
}

struct MouseMoveEvent {
    let position: CGPoint
    let delta: CGSize
    let timestamp: CFTimeInterval
}

enum MouseButton: Int, Codable {
    case left = 0
    case right = 1
    case middle = 2
}

// MARK: - Input Capture Extensions
extension InputManager {
    func toggleKeyboardCapture() {
        if isKeyboardCaptureEnabled {
            stopKeyboardCapture()
        } else {
            startKeyboardCapture()
        }
    }
    
    func toggleMouseCapture() {
        if isMouseCaptureEnabled {
            stopMouseCapture()
        } else {
            startMouseCapture()
        }
    }
    
    func startFullInputCapture() {
        startKeyboardCapture()
        startMouseCapture()
    }
    
    func stopFullInputCapture() {
        stopKeyboardCapture()
        stopMouseCapture()
    }
}

// MARK: - Input Validation and Filtering
extension InputManager {
    private func shouldCaptureKeyEvent(_ event: NSEvent) -> Bool {
        // Filter out system key combinations that should remain local
        let systemKeyCombinations: [UInt16] = [
            55, // Command
            56, // Shift
            57, // Option
            58, // Control
            59, // Caps Lock
            60, // Function
        ]
        
        return !systemKeyCombinations.contains(event.keyCode)
    }
    
    private func shouldCaptureMouseEvent(_ event: NSEvent) -> Bool {
        // Filter out mouse events that should remain local
        // This is a basic implementation - you might want to add more sophisticated filtering
        return true
    }
}

/// When ⌃⌥ releases a captured pointer: ⌃ and ⌥ pressed, with no other modifier, and either of
/// them let go before any other key or mouse button is pressed. It used to release the moment
/// both were down, which made every chord that starts with ⌃⌥ release the pointer on the way:
/// ⌃⌥⌘B (the full-screen controls) or ⌃⌥← for the target. Waiting for the let-go tells ⌃⌥ alone
/// from the start of a longer chord.
///
/// Pure: `InputManager` reports every modifier change and every other key or button pressed.
struct PointerReleaseChord: Equatable {
    static let modifiers: NSEvent.ModifierFlags = [.control, .option]
    /// The modifiers looked at: Caps Lock, Fn and the side bits never count.
    private static let watched: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    /// The watched modifiers as last reported.
    private(set) var held: NSEvent.ModifierFlags = []
    /// ⌃⌥ is down, reached by pressing them, with nothing else pressed since.
    private(set) var isArmed = false

    /// The modifiers are now `flags`. True when this completes the chord: let the pointer go.
    mutating func modifiersChanged(_ flags: NSEvent.ModifierFlags) -> Bool {
        let now = flags.intersection(Self.watched)
        let before = held
        guard now != before else { return false }
        held = now
        if now == Self.modifiers {
            // Pressing ⌃ or ⌥ onto the other arms it; letting go of ⌘ or ⇧ back to ⌃⌥ does not.
            isArmed = before.isStrictSubset(of: Self.modifiers)
            return false
        }
        let completes = isArmed && now.isStrictSubset(of: Self.modifiers)
        isArmed = false
        return completes
    }

    /// A key or a mouse button went down: whatever is held now is part of a chord for the target.
    mutating func otherInputPressed() {
        isArmed = false
    }

    /// The window stopped being key: what it held is no longer known.
    mutating func reset() {
        self = PointerReleaseChord()
    }
}

/// The saved KVMs where ⌘ pressed and let go alone does not tap the target's Windows (Super) key
/// (the Edit… sheet's "Pressing ⌘ alone taps the Windows key"), on this Mac, in
/// `AppEnvironment.defaults`: a dictionary from the saved device's id to "off". On for every
/// other KVM. Kept per device like the boot key, so sync between Macs carries it
/// (`SyncedSetting.perKVMKeys`).
@MainActor
final class CommandTapPreferences {
    nonisolated static let defaultsKey = "overlook.command_tap.v1"
    nonisolated static let offValue = "off"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private var choices: [String: String] {
        (defaults.dictionary(forKey: Self.defaultsKey) as? [String: String]) ?? [:]
    }

    func tapsWindowsKey(deviceID: String) -> Bool {
        choices[deviceID] != Self.offValue
    }

    func setTapsWindowsKey(_ taps: Bool, deviceID: String) {
        var choices = choices
        guard (choices[deviceID] != Self.offValue) != taps else { return }
        choices[deviceID] = taps ? nil : Self.offValue
        defaults.set(choices, forKey: Self.defaultsKey)
    }
}
