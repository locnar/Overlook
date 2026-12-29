import SwiftUI
import Combine

/// Everything one console window drives: its connection, the stream, keyboard and mouse, OCR,
/// screenshots and recordings, and which side panel is open.
///
/// Each console window has one (`ConsoleWindowRoot` makes it), and `SessionRegistry` lists them
/// for the app delegate. They share only the device catalog (`KVMDeviceManager`); none of these
/// objects knows about another window's.
@MainActor
final class ConsoleSession: ObservableObject {
    let connection: SessionConnection
    let webRTCManager: WebRTCManager
    let inputManager: InputManager
    let ocrManager: OCRManager
    let captureManager: CaptureManager
    /// The one-shot OCR snippet (⇧⌘T): drag a box, its text goes on the clipboard.
    let ocrSnippet: OCRSnippet
    /// Owned by the session rather than by `ContentView`: the View menu is built in the `App`
    /// scope, where a view's `@State` is out of reach. The key window hands its session's to the
    /// menu (`focusedSceneObject`).
    let panels: PanelPresentation
    /// The Files panel's storage, transfers and operations; the session's, so a transfer carries
    /// on while the panel is closed.
    let files: KVMFilesModel
    /// The Power menu's wake list and the KVM's default machine for this window's connection.
    let power: TargetPowerModel

    /// This session's handle on the connection log, which tags every line with the session and
    /// its device. Each of its objects that logs is handed this one.
    let log: SessionLog
    /// Sends this window's macOS notifications (`notify`); the app's, or none for a session made
    /// under the test host unless a test hands one.
    let notifier: OverlookNotifier?
    /// How long the target has had no signal, for "The target's picture is back".
    var noSignalTimer = NoSignalTimer()

    /// Asks this session's window to toggle OCR copy mode. OCR mode is that window's view state;
    /// the chord that toggles it, and the menu-bar item, reach it through here.
    let copyModeRequests = PassthroughSubject<Void, Never>()

    /// Whether OCR mode is on: text boxes drawn over the video, and a click or drag shows what is
    /// in it. The window's view state once, kept here now so that starting the OCR snippet can
    /// end it, as the two must not be on together.
    @Published var isOCRModeEnabled = false

    /// Asks this session's window to open the OCR results sheet with a text: the copied-text
    /// notice's Show text.
    let recognizedTextRequests = PassthroughSubject<String, Never>()

    /// The registry listing this session, which a connect asks whether another window already
    /// shows the device.
    weak var registry: SessionRegistry?
    /// The device catalog every session shares.
    let catalog: KVMDeviceManager
    /// A notice for this window that stays until it is dismissed or the window connects again:
    /// "<device> is already open in another window." after linking an address (`answerLink`).
    @Published var sessionNotice: CaptureManager.Notice?
    /// Sees every `bringWindowForward`. Only the tests set it: a session in a test has no window.
    var bringForwardObserver: (() -> Void)?
    /// The window showing this session, once it exists.
    private(set) weak var window: NSWindow?
    /// The device a connect is signing in to, from the moment it starts until the device has
    /// accepted or refused it. After that `connection.connectedDevice` says where the session is.
    @Published private(set) var connectingAddress: DeviceAddress?
    /// How many connects of this session have succeeded: one more each time `connect` signs in
    /// and has started the stream. The stream's own automatic reconnects (a stall, the network
    /// coming back) do not go through `connect` and leave it alone. The window offers to refit
    /// the device's EDID once per connect (`RefitOfferModel`).
    @Published private(set) var connectCount = 0
    /// The refit offer this session's window shows after a connect.
    let refitOffer = RefitOfferModel()
    /// The toolbar's sound button: this window's mute and volume, remembered per KVM.
    let playbackLevel: PlaybackLevelModel
    /// The video's phase and whether the connection is slow: the title's dot and note, the notice
    /// over the video, the stats display and the menu-bar icon.
    let connectionHealth = ConnectionHealthModel()
    /// The window showing this session, as its `ContentView` sees it, and whether it is full
    /// screen.
    let windowState = ConsoleWindowState()
    /// The device a connect is signing in to, as the catalog listed it then, so that a connect to
    /// another of its addresses finds this window.
    private var connectingDevice: KVMDevice?
    /// The window's search for its KVM at another address, when it stopped answering where it was
    /// (`KVMDeviceManager.searchForMoved`).
    @Published var kvmSearch: KVMSearchState = .idle
    /// The connected device presented a certificate other than its pinned one during a
    /// reconnect, and the session ended (`certificateChanged`). The window asks whether to trust
    /// it, then clears this (`clearCertificateChange`).
    @Published private(set) var certificateChange: CertificateChange?
    /// The window was opened for a connect already chosen (from the menu bar), so it does not
    /// open its Connections panel as it appears, as an empty window does.
    var isOpenedToConnect = false
    /// Set as the window closes. A connect still signing in then is undone when it lands.
    private(set) var isClosed = false
    /// Whether a connect has started since the operator last disconnected, so the next teardown
    /// is theirs to log. Quitting tears the connection down without letting go of the device, and
    /// the window then closes over it and tears it down again; the operator disconnected once, so
    /// only the first of these clears this and logs it.
    private var hasConnectionToEnd = false

    private let link: ConsoleSessionLink
    private var cancellables = Set<AnyCancellable>()

    /// `defaults` is for tests, which pass a scratch suite; the app takes `AppEnvironment.defaults`. `link` is
    /// for tests too: the app's reaches the device, the stream and the connection log. So are
    /// `audioPreferences` (the app's sessions all share `AudioPreferences.shared`) and
    /// `connectionLog` (the app's is `ConnectionLog.shared`, which writes the file). The input,
    /// capture and connection settings are the app's shared objects when `defaults` is the app's, and objects of
    /// their own on a test's scratch suite otherwise; a test that wants two sessions on one
    /// settings object passes it. `ocrManager` is for tests as well: the app's reads with Vision.
    /// So is `notifier`: the app's sessions share `OverlookNotifier.shared`.
    init(
        catalog: KVMDeviceManager,
        defaults: UserDefaults = AppEnvironment.defaults,
        link: ConsoleSessionLink? = nil,
        audioPreferences: AudioPreferences? = nil,
        inputPreferences: InputPreferences? = nil,
        capturePreferences: CapturePreferences? = nil,
        connectionPreferences: ConnectionPreferences? = nil,
        connectionLog: ConnectionLog? = nil,
        ocrManager: OCRManager? = nil,
        notifier: OverlookNotifier? = nil
    ) {
        // Made here rather than as the default argument, which is evaluated outside the main actor.
        self.link = link ?? LiveSessionLink()
        self.catalog = catalog
        let log = SessionLog(destination: connectionLog ?? .shared)
        self.log = log
        // A test's session must never ask macOS for permission or post to Notification Center.
        self.notifier = notifier ?? (AppEnvironment.isHostingTests ? nil : .shared)
        let connection = SessionConnection(catalog: catalog, log: log)
        let webRTCManager = WebRTCManager(audioPreferences: audioPreferences, log: log)
        self.connection = connection
        self.webRTCManager = webRTCManager
        inputManager = InputManager(
            defaults: defaults,
            inputPreferences: inputPreferences,
            connectionPreferences: connectionPreferences,
            log: log
        )
        // Tests pass one that reads with a stub instead of Vision.
        self.ocrManager = ocrManager ?? OCRManager()
        captureManager = CaptureManager(
            webRTCManager: webRTCManager,
            connection: connection,
            defaults: defaults,
            preferences: capturePreferences
        )
        panels = PanelPresentation(defaults: defaults)
        playbackLevel = PlaybackLevelModel(preferences: PlaybackLevelPreferences(defaults: defaults))
        files = KVMFilesModel { [weak connection] in connection?.glkvmClient }
        files.follow(connection.$glkvmClient.eraseToAnyPublisher())
        power = TargetPowerModel(defaults: defaults) { [weak connection] in connection?.glkvmClient }
        power.follow(connection.$glkvmClient.eraseToAnyPublisher())
        // The newest decoded frame at full resolution, as a screenshot saves it — not the scaled,
        // throttled frames OCR mode keeps, which are only there while OCR mode is on.
        ocrSnippet = OCRSnippet(ocrManager: self.ocrManager, captureManager: captureManager) { [weak webRTCManager] in
            webRTCManager?.captureHub.latestFrame.flatMap { VideoFrameConversion.pixelBuffer(for: $0) }
        }
        // Here rather than in the window's `onAppear`: the menu-bar agent can connect a session
        // before its window has appeared.
        inputManager.setup(with: webRTCManager)
        // The stream reads the device's video mode through this session's client when Janus does
        // not answer (`GLKVMVideoMode`).
        webRTCManager.readVideoMode = { [weak connection] in
            await connection?.glkvmClient?.readVideoMode()
        }
        // A stall asks the device whether the target's HDMI output is off before reconnecting,
        // and polls it while it is (`TargetSignalWatch`).
        webRTCManager.readTargetSource = { [weak connection] in
            guard let client = connection?.glkvmClient else { throw TargetSourceReadError.noClient }
            return try await client.getStreamerState().source
        }
        // Every reconnect of the video opens the HID socket first if it has died: kvmd runs the
        // video streamer only while that socket is open (`InputManager.ensureHIDSocket`).
        let hidInput = inputManager
        webRTCManager.prepareReconnect = { [weak hidInput] in
            _ = await hidInput?.ensureHIDSocket(timeout: ConsoleSession.hidSocketWaitBeforeVideo)
        }
        // A reconnect that fails on a changed certificate ends the session and asks about it,
        // instead of retrying until it gives up.
        webRTCManager.certificateMismatch = { [weak connection] in
            connection?.certificateMismatch()
        }
        webRTCManager.onCertificateChanged = { [weak self] mismatch in
            self?.certificateChanged(mismatch)
        }

        // Straight off the connection, not mirrored from `ContentView`: the menu-bar agent can
        // connect a session before its window has appeared, and a view-scoped mirror would leave
        // the View menu's Settings item enabled over a dead session (or greyed out over a live one).
        // A weak sink rather than `assign(to:on:)`, which holds its target strongly for as long as
        // the subscription lives.
        let panels = self.panels
        connection.$connectedDevice
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak panels] isActive in
                panels?.isSessionActive = isActive
            }
            .store(in: &cancellables)

        // Window › Window Size offers sizes of the stream's video.
        let windowSize = windowState.windowSize
        webRTCManager.$videoSize
            .removeDuplicates()
            .sink { [weak windowSize] size in
                windowSize?.setVideoSize(size)
            }
            .store(in: &cancellables)

        // The boot key the overlay and the Keyboard menu tap is the one remembered for the
        // connected device.
        let bootKeys = inputManager.bootKeys
        connection.$connectedDevice
            .sink { [weak bootKeys] device in
                bootKeys?.setDevice(id: device?.id, isSaved: device?.isSaved ?? false)
            }
            .store(in: &cancellables)

        // The sound button's level goes to the stream, and follows the KVM the window shows.
        playbackLevel.apply = { [weak webRTCManager] muted, volume in
            webRTCManager?.setOperatorPlayback(muted: muted, volume: volume)
        }
        let level = playbackLevel
        connection.$connectedDevice
            .sink { [weak level] device in
                level?.follow(deviceID: device?.id, isSaved: device?.isSaved ?? false)
            }
            .store(in: &cancellables)

        // Pastes and snippets to a KVM set to always type slowly go slowly.
        let typingInput = inputManager
        connection.$connectedDevice
            .sink { [weak typingInput] device in
                typingInput?.setTypingDevice(id: device?.id, isSaved: device?.isSaved ?? false)
            }
            .store(in: &cancellables)

        // The Power menu's default machine is the one remembered for the connected device, and
        // its notices are the window's brief ones.
        let targetPower = power
        connection.$connectedDevice
            .sink { [weak targetPower] device in
                targetPower?.setDevice(id: device?.id, isSaved: device?.isSaved ?? false)
            }
            .store(in: &cancellables)
        let powerNotices = captureManager
        power.notify = { [weak powerNotices] title, detail, isError in
            powerNotices?.showActionNotice(title: title, detail: detail, isError: isError)
        }

        // The chords keyboard capture keeps for the app act on this session. They used to be
        // posted app-wide, which every window would have answered.
        inputManager.onLocalShortcut = { [weak self] shortcut in
            self?.perform(shortcut)
        }

        // macOS notifications: the stream's drops, long pastes and snippets, and uploads come
        // here, which names the KVM and decides with its window (`OverlookNotifier`).
        let notify: (OverlookNotificationEvent) -> Void = { [weak self] event in
            self?.notify(event)
        }
        webRTCManager.notify = notify
        inputManager.notify = notify
        files.notify = notify
        captureManager.notify = notify
        // The picture is back once frames flow again after a No Signal.
        Publishers.CombineLatest3(
            webRTCManager.$isTargetSignalLost,
            webRTCManager.$isStreamStalled,
            webRTCManager.$isConnected
        )
        .sink { [weak self] signalLost, stalled, connected in
            self?.followTargetSignal(isSignalLost: signalLost, isPictureShowing: connected && !stalled && !signalLost)
        }
        .store(in: &cancellables)

        // The full-screen controls bar: Escape and a click on the video take it down before
        // either can reach the target, and a pointer captured in relative mode is let go as it
        // comes up, so the bar can be clicked.
        let controls = windowState.fullScreenControls
        let input = inputManager
        controls.onShow = { [weak input] in input?.unlockPointer() }
        inputManager.onEscape = { [weak controls] in controls?.escape() ?? false }
        inputManager.onVideoMouseDown = { [weak controls] in controls?.videoClicked() ?? false }

        // The snippet, Save Screenshot and Start Recording are there while a device is connected
        // and its video is on screen; losing either ends a snippet in progress.
        let snippet = ocrSnippet
        let capture = captureManager
        Publishers.CombineLatest3(
            connection.$connectedDevice.map { $0 != nil },
            webRTCManager.$isConnected,
            webRTCManager.$videoSize.map { size in size.map { $0.width > 0 && $0.height > 0 } ?? false }
        )
        .map { $0 && $1 && $2 }
        .removeDuplicates()
        .sink { [weak snippet, weak capture] available in
            snippet?.isAvailable = available
            capture?.isVideoShowing = available
        }
        .store(in: &cancellables)

        // The connection's health follows the stream, and the slow-connection check samples the
        // telemetry once a second while video flows (not while the target has no signal: there
        // are no frames to count then).
        let health = connectionHealth
        let telemetry = webRTCManager.telemetry
        health.readTelemetry = { [weak telemetry] in telemetry?.snapshot }
        Publishers.CombineLatest(
            Publishers.CombineLatest3(
                webRTCManager.$isConnected,
                webRTCManager.$isConnecting,
                webRTCManager.$hasEverConnectedToStream
            ),
            Publishers.CombineLatest3(
                webRTCManager.$isStreamStalled,
                webRTCManager.$isTargetSignalLost,
                webRTCManager.$reconnectAttempt
            )
        )
        .sink { [weak health] stream, trouble in
            guard let health else { return }
            let phase = StreamPhase.of(
                isConnected: stream.0,
                isConnecting: stream.1,
                hasEverConnected: stream.2,
                isStalled: trouble.0,
                isTargetSignalLost: trouble.1,
                reconnectAttempt: trouble.2
            )
            if phase != health.phase {
                health.phase = phase
            }
            health.setMeasuring(phase == .live && stream.0 && !trouble.1)
        }
        .store(in: &cancellables)

        // The snippet's overlay pauses input to the target like a panel or the capture region's
        // overlay does, from the moment it comes up until it goes.
        ocrSnippet.onSelectingChanged = { [weak self] in
            self?.syncInputCaptureWithOverlays()
        }
        // Only one drag tool at a time: OCR mode or a capture-region selection starting ends a
        // snippet in progress (and starting a snippet ends them; see `startOCRSnippet`).
        $isOCRModeEnabled
            .filter { $0 }
            .sink { [weak snippet] _ in snippet?.cancel() }
            .store(in: &cancellables)
        captureManager.$isSelectingRegion
            .filter { $0 }
            .sink { [weak snippet] _ in snippet?.cancel() }
            .store(in: &cancellables)
    }

    /// Runs one of the app's own shortcuts on this session: from its keyboard capture, or from
    /// the menu-bar agent for the active session.
    func perform(_ shortcut: InputManager.LocalShortcut) {
        switch shortcut {
        case .saveScreenshot:
            captureManager.saveScreenshot()
        case .toggleRecording:
            captureManager.toggleRecording()
        case .toggleCopyMode:
            copyModeRequests.send()
        case .copyTextFromArea:
            toggleOCRSnippet()
        case .toggleFullScreenControls:
            windowState.fullScreenControls.toggle()
        case .toggleViewOnly:
            toggleViewOnly()
        case .toggleCleanView:
            windowState.toggleCleanView()
        }
    }

    // MARK: - View only

    /// Whether view only can be turned on or off now: on only while connected, off at any time.
    var canToggleViewOnly: Bool {
        inputManager.isViewOnly || connection.connectedDevice != nil
    }

    /// ⇧⌘M, View › View Only and the toolbar's eye.
    func toggleViewOnly() {
        setViewOnly(!inputManager.isViewOnly)
    }

    /// Turns this window's view only on or off. On, capture stops (`InputManager.setViewOnly`)
    /// and nothing more goes to the target; the video, screenshots, recording, OCR selection and
    /// Copy Text from Area carry on. Off, keyboard and mouse capture start again, or, while a
    /// panel or a drag overlay has input paused, start again once it goes. Turning it on needs a
    /// connected device.
    func setViewOnly(_ viewOnly: Bool) {
        guard viewOnly != inputManager.isViewOnly else { return }
        if viewOnly {
            guard connection.connectedDevice != nil else { return }
            inputManager.setViewOnly(true)
            log.notice(.lifecycle, "View only: nothing is sent to the target")
            return
        }
        inputManager.setViewOnly(false)
        log.notice(.lifecycle, "View only off: keys and the mouse go to the target again")
        guard connection.connectedDevice != nil else { return }
        if panels.isInputCapturePaused {
            panels.pausedCaptureKeyboardWasEnabled = true
            panels.pausedCaptureMouseWasEnabled = true
        } else {
            inputManager.startFullInputCapture()
        }
    }

    // MARK: - OCR snippet

    /// Starts the OCR snippet: OCR mode and a capture-region selection end first, an open panel
    /// closes (the drag needs the video), and the overlay comes up with input to the target
    /// paused. Does nothing while no video is showing.
    func startOCRSnippet() {
        guard ocrSnippet.isAvailable else { return }
        isOCRModeEnabled = false
        captureManager.cancelRegionSelection()
        panels.close()
        ocrSnippet.begin()
    }

    /// ⇧⌘T, the toolbar button and the menu item: start a snippet, or cancel the one whose
    /// overlay is up.
    func toggleOCRSnippet() {
        if ocrSnippet.isSelecting {
            ocrSnippet.cancel()
        } else {
            startOCRSnippet()
        }
    }

    /// The copied-text notice's Show text: the window opens the results sheet with `text`.
    func showRecognizedText(_ text: String) {
        recognizedTextRequests.send(text)
    }

    // MARK: - Input paused behind overlays

    /// Pauses keyboard and mouse capture while something covers the video — a panel, the capture
    /// region's overlay or the OCR snippet's — and restores what was on once nothing does. Called
    /// whenever one of them comes or goes. While paused nothing is sent to the target: keys reach
    /// the app (so Esc can cancel a drag), and clicks, drags and scrolls stay on the overlay.
    func syncInputCaptureWithOverlays() {
        let overlayOpen = panels.isAnyOpen || captureManager.isSelectingRegion || ocrSnippet.isSelecting

        if overlayOpen {
            if panels.isInputCapturePaused == false {
                panels.pausedCaptureKeyboardWasEnabled = inputManager.isKeyboardCaptureEnabled
                panels.pausedCaptureMouseWasEnabled = inputManager.isMouseCaptureEnabled

                if inputManager.isKeyboardCaptureEnabled {
                    inputManager.stopKeyboardCapture()
                }
                if inputManager.isMouseCaptureEnabled {
                    inputManager.stopMouseCapture()
                }

                panels.isInputCapturePaused = true
            }
            return
        }

        guard panels.isInputCapturePaused else { return }

        if connection.connectedDevice != nil {
            if panels.pausedCaptureKeyboardWasEnabled == true {
                inputManager.startKeyboardCapture()
            }
            if panels.pausedCaptureMouseWasEnabled == true {
                inputManager.startMouseCapture()
            }
        }

        panels.pausedCaptureKeyboardWasEnabled = nil
        panels.pausedCaptureMouseWasEnabled = nil
        panels.isInputCapturePaused = false
    }

    // MARK: - Connecting

    /// How a connect ended, for whoever asked for it to report in its own way: the window with
    /// sheets and alerts, the menu-bar agent with modal alerts.
    enum ConnectOutcome {
        /// Signed in, with input started. `streamError` is set when the video did not come up;
        /// the API connection stands regardless, as it always has.
        case connected(KVMDevice, streamError: Error?)
        /// The device turned down the saved token and password, or there was neither.
        case needsPassword
        /// The device has two-factor sign-in on: a password (or the saved one) and the 6-digit
        /// code are needed, or the ones given were turned down.
        case needsTwoFactorCode
        /// The device presented a certificate other than the pinned one.
        case certificateChanged(host: String, port: Int, fingerprint: String)
        case failed(Error)
        /// Another window already shows this device, or is connecting to it. Nothing was done
        /// here; the caller brings that window forward.
        case openElsewhere(ConsoleSession)
        /// The window closed while the connect was under way, and the connect was undone.
        case cancelled

        /// For an outcome that asks for the password (or the password and code) again: the line
        /// the prompt shows when the ones typed for this connect were turned down. Nil for the
        /// first prompt, when nothing typed was tried, and for every other outcome.
        func rejectionNote(typedPassword: Bool, typedCode: Bool) -> String? {
            switch self {
            case .needsPassword where typedPassword:
                return "The password was not accepted."
            case .needsTwoFactorCode where typedCode:
                return "The password or the authenticator code was not accepted."
            default:
                return nil
            }
        }
    }

    /// The one connect path, used by the window and the menu-bar agent alike: sign in, start
    /// keyboard and mouse, tell the device a console is attached, then bring up the video.
    /// `onSignedIn` runs as soon as the device has accepted the session, before the stream (which
    /// can take seconds) — the window closes its Connections panel there.
    func connect(
        to device: KVMDevice,
        password: String? = nil,
        savePassword: Bool = false,
        twoFactorCode: String? = nil,
        onSignedIn: (KVMDevice) -> Void = { _ in }
    ) async -> ConnectOutcome {
        // One window per device, across all of its addresses: the device's id changes once it is
        // saved, and the same device may be reached through another of its addresses.
        if let other = registry?.session(showing: device, excluding: self) {
            return .openElsewhere(other)
        }

        sessionNotice = nil
        // A new connection starts with input on. A Reconnect that signs in again keeps the device
        // it was on, and its view only with it.
        if connection.connectedDevice == nil {
            inputManager.setViewOnly(false)
        }

        // From here on this session's lines name this device, the hang-up of a previous one
        // included: the device it is talking to now is the one an operator would look for.
        log.deviceLabel = SessionLog.label(host: device.host, port: device.port)
        // One attempt, through this one address; nothing here tries another.
        let via = device.address.labelWithTag
        log.notice(.lifecycle, "Connecting via \(via)")
        connectingAddress = device.address
        connectingDevice = device
        hasConnectionToEnd = true
        let connected: KVMDevice
        do {
            connected = try await link.signIn(self, to: device, password: password, savePassword: savePassword, twoFactorCode: twoFactorCode)
            connectingAddress = nil
            connectingDevice = nil
        } catch KVMError.authenticationFailed {
            signInDidNotLand()
            return .needsPassword
        } catch KVMError.twoFactorRequired {
            signInDidNotLand()
            return .needsTwoFactorCode
        } catch KVMError.certificateChanged(let host, let port, let fingerprint) {
            signInDidNotLand()
            // A sign-in again (the Reconnect button, after kvmd forgot the token) leaves the
            // session connected to that address; nothing more goes to it until it is trusted.
            if let connected = connection.connectedDevice,
               DeviceTrustStore.key(host: connected.host, port: connected.port) == DeviceTrustStore.key(host: host, port: port) {
                disconnect()
            }
            return .certificateChanged(host: host, port: port, fingerprint: fingerprint)
        } catch {
            signInDidNotLand()
            log.error(.lifecycle, "Connect via \(via) failed: \(error.localizedDescription)")
            return .failed(error)
        }
        log.notice(.lifecycle, "Connected via \(connected.address.labelWithTag)")

        // Nobody is left to use a connection that lands after its window has gone.
        guard !isClosed else {
            disconnect()
            return .cancelled
        }

        onSignedIn(connected)

        let signedInClient = connection.glkvmClient
        if signedInClient != nil {
            await link.startInput(self)
        }
        // Closing the window while input started has already disconnected; no stream for it.
        guard !isClosed else { return .cancelled }
        // Starting input waits on the KVM (it is told a console is attached). A Disconnect from
        // the window or the menu bar meanwhile, or another connect, ended or replaced this one:
        // no video for a window that now says Disconnected, or shows another KVM.
        guard connection.connectedDevice?.id == connected.id, connection.glkvmClient === signedInClient else {
            log.notice(.lifecycle, "Connect via \(connected.address.labelWithTag) ended before the video started")
            return .cancelled
        }

        do {
            try await link.startStream(self, to: connected)
        } catch {
            connectCount += 1
            return .connected(connected, streamError: error)
        }
        connectCount += 1
        return .connected(connected, streamError: nil)
    }

    // MARK: - Reconnecting

    /// How long a reconnect waits for a new HID socket to open before it starts the video anyway.
    /// The socket opens in well under a second once nginx and kvmd are up.
    static let hidSocketWaitBeforeVideo: Duration = .seconds(3)

    /// What the Reconnect button led to.
    enum ReconnectOutcome {
        /// The session is not connected; there is nothing to reconnect.
        case notConnected
        /// The device presented a certificate other than its pinned one. The session has ended
        /// and `certificateChange` asks about it.
        case certificateChanged
        /// The device still takes the session's token. The HID socket, if it had died, and the
        /// video were brought back up.
        case restarted
        /// The device turned the token down, so the session signed in again through `connect`;
        /// this is how that ended.
        case signedInAgain(ConnectOutcome)
    }

    /// The Reconnect button. kvmd keeps its tokens in memory, so once kvmd restarts it turns down
    /// the token this session signed in with, and the HID socket and the video can only fail
    /// until the session signs in again. The token is checked first. If the device turns it down
    /// the session goes through `connect`, which signs back in with a saved password without
    /// asking, or ends in `.needsPassword` for the window's prompt. Otherwise the video is
    /// reconnected, HID socket first. A check that fails some other way (the device not
    /// answering) reconnects as before, and the stream says what went wrong.
    func reconnect(reason: String) async -> ReconnectOutcome {
        guard let device = connection.connectedDevice else { return .notConnected }
        if await link.isTokenRejected(self) {
            log.notice(.lifecycle, "\(reason): the device turned down the session's token; signing in again")
            return .signedInAgain(await connect(to: device))
        }
        // The token check could not get past the device's certificate: no reconnect can.
        if let mismatch = connection.certificateMismatch() {
            log.error(.lifecycle, "\(reason): \(DeviceTrustStore.key(host: mismatch.host, port: mismatch.port)) presented a certificate other than its pinned one")
            certificateChanged(mismatch)
            return .certificateChanged
        }
        await link.restartStream(self, to: device, reason: reason)
        return .restarted
    }

    /// The device this session is connected to presented a certificate other than its pinned one.
    /// Nothing more is sent to it: the session ends as the operator's Disconnect ends it, and the
    /// window asks whether to trust the new certificate (`certificateChange`). Ignored once the
    /// session has moved on to another device.
    func certificateChanged(_ mismatch: DeviceTrustStore.Mismatch) {
        guard let device = connection.connectedDevice,
              DeviceTrustStore.key(host: device.host, port: device.port)
                == DeviceTrustStore.key(host: mismatch.host, port: mismatch.port) else { return }
        disconnect()
        certificateChange = CertificateChange(device: device, host: mismatch.host, port: mismatch.port, fingerprint: mismatch.actual)
        notify(.reconnectGaveUp(reason: CertificateChange.reason))
    }

    /// The window has shown the certificate question.
    func clearCertificateChange() {
        certificateChange = nil
    }

    /// A sign-in the device did not accept leaves the session as it was: still connected to
    /// whatever it had before, or with nothing for a later teardown to log as a disconnect.
    private func signInDidNotLand() {
        connectingAddress = nil
        connectingDevice = nil
        if connection.connectedDevice == nil {
            hasConnectionToEnd = false
        }
    }

    /// Logs the operator's disconnect for the first teardown since the last connect started, and
    /// nothing for any after it or for a session that never connected.
    private func logOperatorDisconnect() {
        guard hasConnectionToEnd else { return }
        hasConnectionToEnd = false
        log.notice(.lifecycle, "Operator disconnect")
    }

    /// The operator's disconnect, from the window or the menu bar: hang up the stream, tell the
    /// device the console has gone, forget the device, and release whatever is still held on it.
    func disconnect() {
        logOperatorDisconnect()
        // A No Signal the operator disconnected from does not end in "picture is back" next time.
        noSignalTimer.reset()
        link.hangUp(self)
        connection.disconnectFromDevice()
        link.stopInput(self)
        // View only belongs to the connection: the next one starts with input on. (Letting go of
        // the client does this too; this covers a link that does not hand one over.)
        inputManager.setViewOnly(false)
    }

    /// Whether this session shows, or is signing in to, the device at `address`: through that
    /// address, or through another address of the same device.
    func isShowing(_ address: DeviceAddress) -> Bool {
        if let connected = connection.connectedDevice, connected.includes(address) {
            return true
        }
        if let connectingDevice, connectingDevice.includes(address) {
            return true
        }
        return connectingAddress == address
    }

    /// Whether this session shows, or is signing in to, `device` through any of its addresses.
    func isShowing(_ device: KVMDevice) -> Bool {
        if let connected = connection.connectedDevice {
            if connected.id == device.id || device.includes(connected.address) || connected.includes(device.address) {
                return true
            }
        }
        if let connectingDevice {
            if connectingDevice.id == device.id || device.includes(connectingDevice.address) || connectingDevice.includes(device.address) {
                return true
            }
        }
        return false
    }

    /// Neither connected nor connecting, so a connect from the menu bar can use this window.
    var isIdle: Bool {
        connection.connectedDevice == nil && connectingAddress == nil
    }

    // MARK: - Linking an address

    /// What the operator's answer to "This is <device>" did.
    enum LinkOutcome {
        /// Keep separate, or the device is no longer saved: nothing changed.
        case unchanged
        /// The address is the device's now, and so is this session.
        case linked(KVMDevice)
        /// The address is the device's now, but `other`'s window already had the device open: that
        /// window came forward, and this session disconnected and shows a notice.
        case openElsewhere(KVMDevice, other: ConsoleSession)
    }

    /// Carries out the answer to the link prompt shown after this session connected. Add address
    /// adds the address to the device (`DeviceLinkPrompt.answer`). If the device is open in another
    /// window, one window per device holds: that window comes forward, and this one disconnects as
    /// the operator's Disconnect does (a recording is stopped and saved) and stays open,
    /// disconnected, with "<device> is already open in another window." The device's last-used
    /// address then stays as it was, since the window left open is connected through its own;
    /// otherwise the address just added becomes the last-used one.
    @discardableResult
    func answerLink(_ prompt: DeviceLinkPrompt, _ answer: DeviceLinkPrompt.Answer) -> LinkOutcome {
        // Asked before linking: once linked, this session is the device's too.
        let other = answer == .addAddress ? registry?.session(showing: prompt.candidate, excluding: self) : nil
        guard let linked = prompt.answer(answer, catalog: catalog, makeLastUsed: other == nil) else { return .unchanged }
        guard let other else { return .linked(linked) }

        log.notice(.lifecycle, "\(linked.displayName) is already open in another window; disconnecting this one")
        disconnect()
        sessionNotice = Self.alreadyOpenNotice(deviceName: linked.displayName)
        other.bringWindowForward()
        return .openElsewhere(linked, other: other)
    }

    static func alreadyOpenNotice(deviceName: String) -> CaptureManager.Notice {
        CaptureManager.Notice(
            title: "\(deviceName) is already open in another window.",
            detail: nil,
            fileURL: nil,
            isError: false,
            systemImage: "macwindow.on.rectangle"
        )
    }

    // MARK: - The window

    /// Tells the session which window shows it. Keyboard and mouse follow that window's key
    /// status from here on (`InputManager.attach(to:)`).
    func attach(to window: NSWindow?) {
        self.window = window
        inputManager.attach(to: window)
    }

    /// Brings this session's window to the front, and the app with it.
    func bringWindowForward() {
        bringForwardObserver?()
        guard let window else { return }
        NSApp.activate()
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
    }

    /// What closing the window involves, worked out when the operator asks to close it.
    enum CloseDecision: Equatable {
        /// Nothing connected: the window just closes.
        case close
        /// Connected, or connecting: the session disconnects as the window closes.
        case disconnectAndClose
        /// A recording or a time-lapse is running (`running` says which). Closing would end it, so
        /// the operator is asked first.
        case confirmStopRecording(deviceName: String, running: RunningCapture = .recording)
    }

    /// What closing a window would stop.
    enum RunningCapture: Equatable {
        case recording
        case timeLapse
        case both

        init?(isRecording: Bool, isTimeLapseRunning: Bool) {
            switch (isRecording, isTimeLapseRunning) {
            case (true, true): self = .both
            case (true, false): self = .recording
            case (false, true): self = .timeLapse
            case (false, false): return nil
            }
        }
    }

    static func closeDecision(device: KVMDevice?, isConnecting: Bool, isRecording: Bool, isTimeLapseRunning: Bool = false) -> CloseDecision {
        if let running = RunningCapture(isRecording: isRecording, isTimeLapseRunning: isTimeLapseRunning) {
            return .confirmStopRecording(deviceName: device?.displayName ?? "Overlook", running: running)
        }
        if device != nil || isConnecting {
            return .disconnectAndClose
        }
        return .close
    }

    var closeDecision: CloseDecision {
        Self.closeDecision(
            device: connection.connectedDevice,
            isConnecting: connectingAddress != nil,
            isRecording: captureManager.isRecording,
            isTimeLapseRunning: captureManager.timeLapse != nil
        )
    }

    /// The operator confirmed closing a window that is recording or making a time-lapse. Both are
    /// finished first — an MP4 that is never finalized has no index and will not play — and then
    /// the session disconnects; the window closes after that.
    func stopRecordingAndDisconnect() async {
        await captureManager.finishRecordingForTermination()
        await captureManager.finishTimeLapseForTermination()
        disconnect()
    }

    /// The window is closing; it has already agreed to. A connected session disconnects, which is
    /// the same release of held keys and buttons and the same hang-up as quitting, and input stops
    /// following the window. Anything still recording at this point (a close that skipped the
    /// question) is finished by the disconnect.
    func windowWillClose() {
        isClosed = true
        if connection.connectedDevice != nil || connectingAddress != nil {
            disconnect()
        }
        attach(to: nil)
    }

    /// The quit path for this session. A running recording and time-lapse are finalized first — an
    /// unfinished MP4 has no index and will not play — then held keys and buttons are released on
    /// the remote, and the video session is hung up rather than left to time out on the device.
    func shutDownForTermination() async {
        await captureManager.finishRecordingForTermination()
        await captureManager.finishTimeLapseForTermination()
        logOperatorDisconnect()
        await link.shutDown(self)
    }
}

// MARK: - What a session does outside the app

/// The steps of a connect and a disconnect that reach outside the app: the device's HTTP API, its
/// HID socket, the video stream, and the connection log all of them write to. The session decides
/// the order and keeps its own state; the steps themselves sit behind this so tests can stand a
/// recorder in for them, with no device on the network and nothing in the operator's log.
@MainActor
protocol ConsoleSessionLink {
    /// Checks the device is reachable, signs in, saves it, and points the session's connection at
    /// it. Throws `KVMError.authenticationFailed` when a password is needed.
    func signIn(_ session: ConsoleSession, to device: KVMDevice, password: String?, savePassword: Bool, twoFactorCode: String?) async throws -> KVMDevice
    /// Hands the signed-in client to keyboard and mouse, starts capturing them, and tells the
    /// device a console is attached.
    func startInput(_ session: ConsoleSession) async
    /// Brings up the video. A newer connect superseding this one is not an error.
    func startStream(_ session: ConsoleSession, to device: KVMDevice) async throws
    /// Whether the device turns down the token the session signed in with: an auth rejection
    /// (`SessionConnection.isAuthRejection`) of `api/auth/check`. False when it takes the token,
    /// when it could not be asked, and when there is no client.
    func isTokenRejected(_ session: ConsoleSession) async -> Bool
    /// Reconnects the video of a signed-in session; the stream opens the HID socket first if it
    /// has died (`WebRTCManager.prepareReconnect`).
    func restartStream(_ session: ConsoleSession, to device: KVMDevice, reason: String) async
    /// Hangs up the stream and tells the device the console has gone. Runs while the connection
    /// still holds the device and its client.
    func hangUp(_ session: ConsoleSession)
    /// Lets go of the HID socket (releasing anything held on the target) and stops capturing.
    func stopInput(_ session: ConsoleSession)
    /// Quiesces input — every held key and button released — and hangs up, for process exit.
    func shutDown(_ session: ConsoleSession) async
}

/// The app's link: everything here is what `ContentView` and `MenuBarAgent` each used to do
/// themselves, in the same order.
struct LiveSessionLink: ConsoleSessionLink {
    func signIn(_ session: ConsoleSession, to device: KVMDevice, password: String?, savePassword: Bool, twoFactorCode: String?) async throws -> KVMDevice {
        // A failure is logged by the session, with the address it tried; a password prompt or a
        // certificate question is the operator's next step, not a failure.
        try await session.connection.connectToDevice(device, password: password, savePassword: savePassword, twoFactorCode: twoFactorCode)
    }

    func startInput(_ session: ConsoleSession) async {
        guard let client = session.connection.glkvmClient else { return }
        session.inputManager.setGLKVMClient(client)
        session.inputManager.startFullInputCapture()
        // Here rather than as the client changes, so only the app's own connects read the KVM's
        // power features (tests sign in with links of their own).
        session.power.start()
        try? await client.setHidConnected(true)
    }

    func startStream(_ session: ConsoleSession, to device: KVMDevice) async throws {
#if canImport(WebRTC)
        do {
            try await session.webRTCManager.connect(to: device)
        } catch WebRTCError.superseded {
            // The operator's own later action replaced this attempt; nothing to report.
        } catch let error as NativeWebRTCVideoModeError {
            // Logged once already, by the stream.
            throw error
        } catch {
            session.log.error(.lifecycle, "WebRTC connect failed, API still connected: \(error.localizedDescription)")
            throw error
        }
#endif
    }

    func isTokenRejected(_ session: ConsoleSession) async -> Bool {
        guard let client = session.connection.glkvmClient else { return false }
        do {
            try await client.authCheck()
            return false
        } catch {
            return SessionConnection.isAuthRejection(error)
        }
    }

    func restartStream(_ session: ConsoleSession, to device: KVMDevice, reason: String) async {
        await session.webRTCManager.reconnect(to: device, reason: reason)
    }

    func hangUp(_ session: ConsoleSession) {
        session.webRTCManager.disconnect()
        let client = session.connection.glkvmClient
        Task {
            try? await client?.setHidConnected(false)
        }
    }

    func stopInput(_ session: ConsoleSession) {
        session.inputManager.setGLKVMClient(nil)
        session.inputManager.stopFullInputCapture()
    }

    func shutDown(_ session: ConsoleSession) async {
        await session.inputManager.shutdown()
        session.webRTCManager.disconnect()
    }
}

extension View {
    /// Hands a session's objects to the views of the window that shows it.
    @MainActor
    func consoleSession(_ session: ConsoleSession) -> some View {
        environmentObject(session)
            .environmentObject(session.connection)
            .environmentObject(session.webRTCManager)
            // Telemetry is a separate observable so only the views that render stats
            // re-evaluate when it ticks.
            .environmentObject(session.webRTCManager.telemetry)
            .environmentObject(session.inputManager)
            .environmentObject(session.inputManager.bootKeys)
            .environmentObject(session.ocrManager)
            .environmentObject(session.captureManager)
            .environmentObject(session.ocrSnippet)
            .environmentObject(session.panels)
            .environmentObject(session.files)
            .environmentObject(session.power)
            .environmentObject(session.refitOffer)
            .environmentObject(session.connectionHealth)
            .environmentObject(session.windowState)
            .environmentObject(session.webRTCManager.audioPreferences)
            // The log every window shares, and which session's lines are this window's.
            .environmentObject(session.log.store)
            .environment(\.connectionLogSessionID, session.log.sessionID)
            // For the menus, which act on whichever window is key: the scene's focused objects
            // are that window's, and nil while no console window is key.
            .focusedSceneObject(session.panels)
            .focusedSceneObject(session.captureManager)
            .focusedSceneObject(session.ocrSnippet)
            .focusedSceneObject(session)
            .focusedSceneObject(session.connection)
            .focusedSceneObject(session.inputManager)
            .focusedSceneObject(session.inputManager.bootKeys)
            .focusedSceneObject(session.power)
            .focusedSceneObject(session.windowState)
            .focusedSceneObject(session.windowState.fullScreenControls)
            .focusedSceneObject(session.windowState.windowSize)
    }
}

/// Where a window's search for its KVM at another address has got to.
/// A connected device's certificate stopped matching its pin during a reconnect: which device,
/// and the certificate it presents now. The window's Certificate Changed alert asks about it.
struct CertificateChange: Equatable {
    let device: KVMDevice
    let host: String
    let port: Int
    let fingerprint: String

    /// Why the session ended, in its notification.
    static let reason = "The KVM presented a different certificate. Overlook disconnected; its window asks whether to trust it."
}

enum KVMSearchState: Equatable {
    case idle
    case searching
    /// Found there; the window is connecting to it.
    case found(DeviceAddress)
    case failed(String)

    /// How long the video has to have been lost before the search is offered.
    static let offerAfter: TimeInterval = 30

    /// The line under the overlay's buttons, if any.
    var message: String? {
        switch self {
        case .idle: return nil
        case .searching: return "Searching this Mac's networks for the KVM's certificate…"
        case .found(let address): return "Found at \(address.labelWithTag). Connecting…"
        case .failed(let message): return message
        }
    }
}
