import AppKit
import SwiftUI

// MARK: - Full screen: the toolbar, and the controls bar

/// What full screen asks of macOS for a console window. The toolbar stays in full screen, as
/// Safari's, Xcode's and Finder's does, and hides with the menu bar: pushing the pointer to the
/// top of the screen slides the menu bar, the title bar and the toolbar down together, over the
/// video, and they stay while the pointer is on them. The video keeps the whole screen below
/// the notch; nothing is taken from it for the toolbar.
enum FullScreenPresentation {
    /// What the window's delegate answers to `window(_:willUseFullScreenPresentationOptions:)`:
    /// what macOS proposes, with the toolbar hiding along with the menu bar. `.autoHideToolbar`
    /// is valid only with `.fullScreen` and `.autoHideMenuBar`, so both are added too.
    static func options(proposed: NSApplication.PresentationOptions) -> NSApplication.PresentationOptions {
        proposed.union([.fullScreen, .autoHideMenuBar, .autoHideToolbar])
    }
}

/// Where the controls bar sits: just below the notch, `FullScreenControls.barGap` down,
/// centred across the screen.
enum FullScreenControlsLayout {
    /// How far below the window's top the notch strip reaches (`safeAreaInsets.top`), in points:
    /// the bar goes below it. A full-screen window on a notched display normally starts below the
    /// camera housing already, which makes this 0; it is more only for a window that reaches
    /// up into the strip. Screen coordinates (y grows upwards).
    static func topInset(screenFrame: CGRect, screenSafeAreaTop: CGFloat, windowFrame: CGRect) -> CGFloat {
        let windowTopBelowScreenTop = screenFrame.maxY - windowFrame.maxY
        return max(0, screenSafeAreaTop - windowTopBelowScreenTop)
    }

    /// `topInset` for `window` on its screen now; 0 without a window or a screen.
    @MainActor
    static func liveTopInset(in window: NSWindow?) -> CGFloat {
        guard let window, let screen = window.screen else { return 0 }
        return topInset(screenFrame: screen.frame, screenSafeAreaTop: screen.safeAreaInsets.top, windowFrame: window.frame)
    }
}

/// The controls bar in full screen: Connections, then the toolbar's capture, OCR and tools
/// groups, in the toolbar's order. Fit window to guest is left out: in full screen the screen
/// sets the window's size.
///
/// It is the keyboard's way to the controls; the pointer's is the toolbar, which comes down with
/// the menu bar (`FullScreenPresentation`). It comes up only with ⌃⌥⌘B (also View › Show
/// Full-Screen Controls), never by the pointer, and stays until ⌃⌥⌘B again, Escape, a click
/// anywhere off the bar, or leaving full screen. The click that takes it down goes no further:
/// it does not reach the video or the target. When to show and hide is
/// `FullScreenControlsVisibility`'s; `FullScreenControlsModel` feeds it.
struct FullScreenControls: View {
    @ObservedObject var model: FullScreenControlsModel
    @EnvironmentObject private var captureManager: CaptureManager
    @EnvironmentObject private var session: ConsoleSession
    let isConnected: Bool
    let onConnections: () -> Void
    let onLog: () -> Void
    let onSettings: () -> Void
    let onFiles: () -> Void

    /// The space between the notch (or the screen's top) and the bar, in points.
    static let barGap: CGFloat = 6

    var body: some View {
        ZStack(alignment: .top) {
            if model.isShown {
                // Everything off the bar: a click there takes the bar down, and is not the video's.
                ClickCatcher(onClick: { _ = model.videoClicked() })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                bar
                    .background(PointerArea(tracker: model.menus))
                    .padding(.top, model.topInset + Self.barGap)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Measured from the window's top, not from a safe area: `topInset` is the notch's.
        .ignoresSafeArea()
        .onAppear {
            model.activate()
        }
        .onDisappear {
            model.deactivate()
        }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Button(action: onConnections) {
                Image(systemName: "personalhotspot")
                    .consoleControlIcon()
            }
            .help("Connections")

            Divider()
                .frame(height: 18)

            // The sound: mute, and the volume slider.
            PlaybackMuteButton(level: session.playbackLevel, audio: session.webRTCManager.audioPreferences, isConnected: isConnected)
            PlaybackVolumeButton(
                level: session.playbackLevel,
                audio: session.webRTCManager.audioPreferences,
                isConnected: isConnected,
                deviceName: session.connection.connectedDevice?.displayName
            )

            Divider()
                .frame(height: 18)

            // Capture: region, screenshot, record and what a recording keeps, and a running
            // time-lapse.
            CaptureRegionToggle(isConnected: isConnected)
            ScreenshotButton()
            RecordingButton()
            RecordingModePicker()
            if let timeLapse = captureManager.timeLapse {
                TimeLapseStatusButton(timeLapse: timeLapse, onStop: { captureManager.stopTimeLapse() })
            }

            Divider()
                .frame(height: 18)

            // OCR: OCR selection, then Copy Text from Area.
            OCRSelectionToggle(isConnected: isConnected)
            OCRSnippetButton()

            Divider()
                .frame(height: 18)

            // Tools: Files, the log, then Settings.
            Button(action: onFiles) {
                KVMFilesToolbarIcon()
            }
            .disabled(!isConnected)
            .help("Files on the KVM")

            ConnectionLogToolbarButton(action: onLog)

            Button(action: onSettings) {
                KVMPanelGearIcon()
            }
            .disabled(!isConnected)
            .help("Settings")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

/// When the controls bar is up. Pure: the model hands it each thing that happens, and it says
/// what the bar does.
///
/// - Available only in full screen, with the bar in the window (`becameAvailable`); `reset`
///   when full screen ends, or a panel takes the bar's place. Outside full screen ⌃⌥⌘B does
///   nothing.
/// - ⌃⌥⌘B (`toggle`) brings it up, and takes it down again.
/// - Escape (`escape`) and a click off the bar (`videoClicked`) take it down. Both are
///   Overlook's while it is up: the target sees neither.
/// - While a menu opened from the bar is open (the record-mode pop-up's), Escape and clicks are
///   the menu's: they close it, and the bar stays.
/// - Leaving full screen (`reset`) takes it down whatever else is going on.
struct FullScreenControlsVisibility: Equatable {
    private(set) var isAvailable = false
    private(set) var isShown = false
    private(set) var isMenuOpen = false

    /// Full screen, with the bar in the window: ⌃⌥⌘B can bring it up.
    mutating func becameAvailable() {
        isAvailable = true
    }

    /// Down and forgotten, and ⌃⌥⌘B does nothing until `becameAvailable`: leaving full screen,
    /// or the bar leaving the window.
    mutating func reset() {
        self = FullScreenControlsVisibility()
    }

    /// ⌃⌥⌘B or the View menu's item: up, or down. Whether it did anything: nothing outside full
    /// screen.
    @discardableResult
    mutating func toggle() -> Bool {
        guard isAvailable else { return false }
        if isShown {
            hide()
        } else {
            isShown = true
        }
        return true
    }

    /// Escape: down, when up. Whether Overlook took the key, so it can be kept from the target.
    mutating func escape() -> Bool {
        takeDown()
    }

    /// A click off the bar, with any button: down, when up. Whether Overlook took the click; a
    /// click it took goes no further, not to the video and not to the target.
    mutating func videoClicked() -> Bool {
        takeDown()
    }

    /// A menu opened from the bar.
    mutating func menuOpened() {
        guard isShown else { return }
        isMenuOpen = true
    }

    /// The last menu opened from the bar closed.
    mutating func menuClosed() {
        isMenuOpen = false
    }

    /// Escape's and a click's: taken while the bar is up, and down unless a menu from it is open.
    private mutating func takeDown() -> Bool {
        guard isShown else { return false }
        if !isMenuOpen {
            hide()
        }
        return true
    }

    private mutating func hide() {
        isShown = false
        isMenuOpen = false
    }
}

/// The controls bar of one console window: whether it is up, and where. The window's
/// `ConsoleWindowState` owns it, so the ⌃⌥⌘B chord, Escape, a click on the video and the View
/// menu reach it as well as the view.
@MainActor
final class FullScreenControlsModel: ObservableObject {
    @Published private(set) var isShown = false
    /// How far down the bar goes for the notch, from `FullScreenControlsLayout`; measured each
    /// time it comes up.
    @Published private(set) var topInset: CGFloat = 0

    private(set) var visibility = FullScreenControlsVisibility()
    let menus = FullScreenControlsMenuTracker()

    /// The console window, for its screen and its Escape.
    weak var window: NSWindow?
    /// Called as the bar comes up. The session lets go of a pointer captured in relative mode
    /// here, so the bar can be clicked.
    var onShow: (@MainActor () -> Void)?

    /// Takes Escape while the bar is up and keys are not being sent to the target (no device
    /// connected, say). While they are, `InputManager` hands Escape here first.
    private var escapeMonitor: Any?

    /// Full screen, with the bar in the window.
    var isActive: Bool { visibility.isAvailable }

    init() {
        menus.onMenuOpened = { [weak self] in
            self?.visibility.menuOpened()
        }
        menus.onMenuClosed = { [weak self] in
            self?.visibility.menuClosed()
        }
    }

    /// The bar is in the window (full screen, no panel open): ⌃⌥⌘B can bring it up.
    func activate() {
        guard !visibility.isAvailable else { return }
        visibility.becameAvailable()
        menus.start()
    }

    /// The bar left the window (full screen ended, or a panel opened): down, and ⌃⌥⌘B does
    /// nothing until it is back.
    func deactivate() {
        menus.stop()
        visibility.reset()
        publish()
    }

    /// ⌃⌥⌘B and View › Show Full-Screen Controls. Nothing outside full screen.
    func toggle() {
        guard visibility.toggle() else { return }
        publish()
    }

    /// Escape: takes the bar down when it is up. True when it was up, so the key goes no further.
    func escape() -> Bool {
        let taken = visibility.escape()
        publish()
        return taken
    }

    /// A click on the video, or anywhere else off the bar: takes the bar down when it is up.
    /// True when it was up: the click is Overlook's, and neither its press nor its release goes
    /// to the target.
    func videoClicked() -> Bool {
        let taken = visibility.videoClicked()
        publish()
        return taken
    }

    private func publish() {
        let shown = visibility.isShown
        if shown {
            installEscapeMonitor()
        } else {
            removeEscapeMonitor()
        }
        guard shown != isShown else { return }
        if shown {
            topInset = FullScreenControlsLayout.liveTopInset(in: window)
        }
        withAnimation(.easeInOut(duration: 0.15)) {
            isShown = shown
        }
        if shown {
            onShow?()
        }
    }

    private func installEscapeMonitor() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == FullScreenControlsModel.escapeKeyCode,
                  event.modifierFlags.intersection(InputManager.chordModifiers).isEmpty else { return event }
            let windowNumber = event.windowNumber
            let taken = MainActor.assumeIsolated {
                guard let self, let window = self.window, windowNumber == window.windowNumber else { return false }
                return self.escape()
            }
            return taken ? nil : event
        }
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
        }
        escapeMonitor = nil
    }

    /// Escape's key code (`kVK_Escape`).
    nonisolated static let escapeKeyCode: UInt16 = 53
}

/// The full-screen controls' entry in the View menu, after the toolbar's items and before
/// Enter/Exit Full Screen: shows or hides the bar, with its chord ⌃⌥⌘B. Only in full screen,
/// where the bar is. While keys are being sent to the target the menus never see the chord, so
/// `InputManager` keeps it and toggles the bar itself.
struct FullScreenControlsCommands: Commands {
    @FocusedObject private var windowState: ConsoleWindowState?
    @FocusedObject private var controls: FullScreenControlsModel?

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Divider()

            Toggle(Self.menuTitle, isOn: Binding(
                get: { controls?.isShown ?? false },
                set: { _ in controls?.toggle() }
            ))
            .keyboardShortcut("b", modifiers: [.control, .option, .command])
            .disabled(!(windowState?.isFullScreen ?? false))
        }
    }

    static let menuTitle = "Show Full-Screen Controls"
}

/// Knows when a menu opened from the full-screen controls' bar is open.
///
/// AppKit says when any menu in the app starts and stops tracking
/// (`NSMenu.didBeginTrackingNotification`, `didEndTrackingNotification`, with the menu as the
/// object). A menu is the bar's when it is not part of the main menu and the click that opened it
/// was inside the bar, in this window: the record-mode pop-up's, or any other control's on the bar
/// that opens a menu. Other windows' menus, the menu bar's and the video's are left alone.
///
/// SwiftUI's menu-style picker is not an `NSPopUpButton` (it draws itself and tracks its menu as
/// it is clicked), so the menu cannot be matched to a control; where the click was is what ties
/// it to the bar.
@MainActor
final class FullScreenControlsMenuTracker {
    /// A view as large as the bar, for asking where the pointer is.
    weak var barView: NSView?

    var onMenuOpened: (() -> Void)?
    /// The last menu opened from the bar closed.
    var onMenuClosed: (() -> Void)?

    /// Where the pointer is in a window's coordinates, or nil when it is not that window's to
    /// judge. Tests set it; the app uses `livePointerLocation(in:)`.
    var pointerLocation: @MainActor (NSWindow) -> NSPoint? = { FullScreenControlsMenuTracker.livePointerLocation(in: $0) }

    private var openMenus: Set<ObjectIdentifier> = []
    private var observers: [NSObjectProtocol] = []

    var isMenuOpen: Bool { !openMenus.isEmpty }

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] note in
                guard let menu = note.object as? NSMenu else { return }
                MainActor.assumeIsolated { self?.menuBegan(menu) }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] note in
                guard let menu = note.object as? NSMenu else { return }
                MainActor.assumeIsolated { self?.menuEnded(menu) }
            },
        ]
    }

    func stop() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        openMenus.removeAll()
    }

    func register(_ view: NSView) {
        barView = view
    }

    func menuBegan(_ menu: NSMenu) {
        guard owns(menu) else { return }
        let wasOpen = isMenuOpen
        openMenus.insert(ObjectIdentifier(menu))
        if !wasOpen {
            onMenuOpened?()
        }
    }

    func menuEnded(_ menu: NSMenu) {
        guard openMenus.remove(ObjectIdentifier(menu)) != nil, openMenus.isEmpty else { return }
        onMenuClosed?()
    }

    /// Whether `menu` was opened from the bar.
    func owns(_ menu: NSMenu) -> Bool {
        guard !Self.isInMainMenu(menu) else { return false }
        return isPointer(in: barView)
    }

    /// The click that is being handled, when it is in `window`; otherwise the pointer, when
    /// `window` has the keyboard (a menu opened from the keyboard, or a menu closing, whose last
    /// event is in the menu's own window). Nil for a window that is neither.
    static func livePointerLocation(in window: NSWindow) -> NSPoint? {
        if let event = NSApp.currentEvent, event.window === window, mouseEventTypes.contains(event.type) {
            return event.locationInWindow
        }
        guard window.isKeyWindow else { return nil }
        return window.mouseLocationOutsideOfEventStream
    }

    private static let mouseEventTypes: Set<NSEvent.EventType> = [
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
        .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .mouseMoved,
    ]

    private func isPointer(in view: NSView?) -> Bool {
        guard let view, let window = view.window, let location = pointerLocation(window) else { return false }
        return view.bounds.contains(view.convert(location, from: nil))
    }

    private static func isInMainMenu(_ menu: NSMenu) -> Bool {
        guard let mainMenu = NSApp.mainMenu else { return false }
        var current: NSMenu? = menu
        while let candidate = current {
            if candidate === mainMenu { return true }
            current = candidate.supermenu
        }
        return false
    }
}

/// An empty view the size of the bar, handed to the tracker so it can ask where the pointer is.
/// It takes no clicks: the buttons get them.
private struct PointerArea: NSViewRepresentable {
    let tracker: FullScreenControlsMenuTracker

    final class AreaView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> AreaView {
        let view = AreaView(frame: .zero)
        tracker.register(view)
        return view
    }

    func updateNSView(_ nsView: AreaView, context: Context) {
        tracker.register(nsView)
    }
}

/// Lies over the window under the controls bar while it is up. A press with any button takes
/// the bar down (`onClick`), and the press and its release stop here: the video under it never
/// sees them, so nothing of the click reaches the target, and in relative mode it does not
/// capture the pointer. Scrolling stops here too while the bar is up.
private struct ClickCatcher: NSViewRepresentable {
    let onClick: () -> Void

    final class CatcherView: NSView {
        var onClick: (() -> Void)?

        /// The first click on the window takes the bar down, whether or not the window was key.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) { onClick?() }
        override func rightMouseDown(with event: NSEvent) { onClick?() }
        override func otherMouseDown(with event: NSEvent) { onClick?() }

        // Kept from the responder chain, which would hand them on.
        override func mouseUp(with event: NSEvent) {}
        override func rightMouseUp(with event: NSEvent) {}
        override func otherMouseUp(with event: NSEvent) {}
        override func mouseDragged(with event: NSEvent) {}
        override func rightMouseDragged(with event: NSEvent) {}
        override func otherMouseDragged(with event: NSEvent) {}
        override func scrollWheel(with event: NSEvent) {}
    }

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView(frame: .zero)
        view.onClick = onClick
        return view
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.onClick = onClick
    }
}
