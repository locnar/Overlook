import SwiftUI
import Foundation
import AppKit

struct ContentView: View {
    @EnvironmentObject var webRTCManager: WebRTCManager
    @EnvironmentObject var inputManager: InputManager
    @EnvironmentObject var ocrManager: OCRManager
    @EnvironmentObject var kvmDeviceManager: KVMDeviceManager
    @EnvironmentObject var connection: SessionConnection
    @EnvironmentObject var captureManager: CaptureManager
    @EnvironmentObject private var session: ConsoleSession
    
    /// The device chosen in the Connections panel, held by address: see `ConnectionsPopoverView`.
    @State private var selectedAddress: DeviceAddress?
    @State private var isConnected = false
    @State private var isShowingOCRResult = false
    @State private var selectedText = ""

    @State private var showingManualConnect = false
    @State private var manualHostPort = ""
    @State private var manualPort = "443"

    @State private var manualPassword = ""
    @State private var manualSavePassword = false

    @State private var showingPasswordPrompt = false
    @State private var pendingPasswordDevice: KVMDevice?
    @State private var pendingPassword = ""
    @State private var pendingSavePassword = false
    /// The password prompt asks for an authenticator code as well.
    @State private var pendingAsksForCode = false
    @State private var connectionErrorMessage: String?
    @State private var certificatePrompt: CertificateChangePrompt?
    /// The Edit… sheet's state while it is open.
    @State private var editingDevice: DeviceEditModel?
    /// "This is <device>": a new address whose certificate matches a saved device's.
    @State private var linkPrompt: DeviceLinkPrompt?

    @State private var didAutoOpenConnections = false
    /// Since when the video has been lost while the session is signed in; nil otherwise. The
    /// overlay offers Search for KVM once it has been lost for `KVMSearchState.offerAfter`.
    @State private var streamLostSince: Date?

    /// The width the panels sit in. Read through a preference key rather than by wrapping the
    /// body in a `GeometryReader`, which would change the root layout.
    @State private var containerWidth: CGFloat = 0

    /// Which trailing-edge panel is open. Owned by the app so the View menu can drive it, and a
    /// single optional so two panels cannot be open at once.
    @EnvironmentObject private var panels: PanelPresentation

    /// Read-only views onto `panels`, so the places that only *ask* whether a panel is up read
    /// as before. Everything that *changes* one goes through `panels`.
    private var showingSettings: Bool { panels.isOpen(.settings) }
    private var showingConnections: Bool { panels.isOpen(.connections) }
    private var showingLog: Bool { panels.isOpen(.log) }
    private var showingFiles: Bool { panels.isOpen(.files) }

    /// The catalog's current entry for the chosen device. The connected device's entry when the
    /// address chosen is no longer any device's: the Edit sheet can remove the address a session
    /// is connected through, and the session carries on.
    private var selectedDevice: KVMDevice? {
        if let address = selectedAddress, let device = kvmDeviceManager.device(at: address) {
            return device
        }
        guard let connected = connection.connectedDevice else { return nil }
        return kvmDeviceManager.availableDevices.first { $0.id == connected.id }
    }

    private var availablePanelWidth: Double? {
        containerWidth > 0 ? Double(containerWidth) : nil
    }

    /// Clamped here, not only when the operator drags. A width saved on a wide display — or one
    /// left behind after the window was made narrower — would otherwise render a panel wider than
    /// the window, and since the resize handle sits on its leading edge, the handle itself is the
    /// part that gets clipped away. There would be no way back short of deleting the default.
    private var panelWidth: CGFloat {
        CGFloat(PanelPresentation.clampWidth(panels.width, available: availablePanelWidth))
    }

    /// The settings panel is unmounted while closed, so its survivable state (loaded config,
    /// keymaps, streamer state, section expansion, drafts) is owned here instead.
    @StateObject private var settingsPanelModel = WebUISettingsPanelModel()

    /// Fit this Mac for this window: the sizes on the window's screen, for the EDID picker and
    /// for drawing a fitted stream at exact scale.
    @StateObject private var fitThisMac = FitThisMacModel()

    /// "Fitted for another screen": offered once per connect when the device's EDID is one of
    /// Overlook's sized for another Mac. The session's, so it is this window's alone.
    @EnvironmentObject private var refitOffer: RefitOfferModel

    /// This window, and whether it is in macOS full screen. The session's, handed the window by
    /// `ConsoleWindowHook` as soon as the view is in it.
    @EnvironmentObject private var windowState: ConsoleWindowState

    private var isFullscreen: Bool { windowState.isFullScreen }

    /// Chosen in Settings › General; every console window follows it.
    @AppStorage(AppAppearance.key) private var appAppearance: String = AppAppearance.system.rawValue

    private var preferredColorScheme: ColorScheme? {
        switch appAppearance {
        case "light":
            return .light
        case "dark":
            return .dark
        default:
            return nil
        }
    }

    /// The device the title names: the connected one while connected, otherwise the one chosen
    /// in this window. The window's own title is its name, or "Overlook" with none: with several
    /// windows open that is what tells them apart in the Window menu, Mission Control and a
    /// meeting app's window picker, and every one of them is a GLKVM.
    static func titleDevice(connectedDevice: KVMDevice?, selectedDevice: KVMDevice?, isConnected: Bool) -> KVMDevice? {
        isConnected ? (connectedDevice ?? selectedDevice) : selectedDevice
    }

    private var titleDevice: KVMDevice? {
        Self.titleDevice(connectedDevice: connection.connectedDevice, selectedDevice: selectedDevice, isConnected: isConnected)
    }

    /// The title drawn in the toolbar: the device, the connection's dot and a note.
    private var consoleTitle: some View {
        ConsoleTitleView(
            deviceName: titleDevice?.displayName,
            isConnected: isConnected,
            isViewOnly: inputManager.isViewOnly,
            isRelativeMouse: inputManager.isRelativeMouseMode,
            isPointerLocked: inputManager.isPointerLocked,
            connectedVia: connection.connectedDevice?.address,
            isOnTop: windowState.floatsOnTop
        )
    }

    /// macOS 26 gives each toolbar item a glass pill, which the title goes without.
    private static var toolbarHasGlass: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    /// View › Show Stats, for every window on this Mac.
    @AppStorage(StreamStatsOverlay.showStatsKey) private var showsStats = false

    private func applyAppAppearance() {
        AppAppearance.apply(appAppearance)
    }
    
    var body: some View {
        ZStack(alignment: .trailing) {
            // One video view in and out of full screen, so it keeps its state; in full screen it
            // fills the window, to the screen's edges below the notch. The toolbar comes down
            // over it with the menu bar and takes none of its room.
            VideoSurfaceView(
                isOCRModeEnabled: $session.isOCRModeEnabled,
                selectedText: $selectedText,
                isShowingOCRResult: $isShowingOCRResult,
                onReconnect: { reconnect() },
                streamLostSince: streamLostSince,
                kvmSearch: session.kvmSearch,
                searchChoices: { searchChoices() },
                onSearch: { searchForKVM($0) }
            )
            // Clean view runs the content under the hidden title bar, and the video fills it.
            .ignoresSafeArea(.all, edges: isFullscreen || windowState.isCleanView ? .all : [])
            .allowsHitTesting(!panels.isAnyOpen)

            // The controls bar, for the keyboard: ⌃⌥⌘B in full screen. The pointer's way is the
            // toolbar, which comes down with the menu bar.
            if isFullscreen && !panels.isAnyOpen {
                FullScreenControls(
                    model: windowState.fullScreenControls,
                    isConnected: isConnected,
                    onConnections: { togglePanel(.connections) },
                    onLog: { togglePanel(.log) },
                    onSettings: { togglePanel(.settings) },
                    onFiles: { togglePanel(.files) }
                )
                .transition(.opacity)
            }

            // Capture feedback over the video: a flash per screenshot, a recording badge top-right
            // (in full screen the toolbar is out of sight until the pointer pushes to the top, so
            // this is the indicator there), and the saved/failed toast bottom-right. All sit under
            // the panels and their dimming layer.
            ScreenshotFlash(trigger: captureManager.screenshotFlashCount)

            // The stats display (View › Show Stats) goes under the badge, top right too. Neither
            // the stats nor the connection notice is drawn into screenshots or recordings, which
            // are made from the decoded frames.
            VStack(alignment: .trailing, spacing: 8) {
                if captureManager.isRecording, let mode = captureManager.activeRecordingMode {
                    RecordingBadge(clock: captureManager.clock, mode: mode, isCropped: captureManager.activeRecordingRegion != nil)
                        .transition(.opacity)
                }
                if showsStats && isConnected && !windowState.isCleanView {
                    StreamStatsOverlay()
                        .transition(.opacity)
                }
            }
            .padding(.top, isFullscreen ? 10 : 12)
            .padding(.trailing, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            // The connection's notice, top center: slow, or lost. Not in clean view, which draws
            // nothing over the video.
            if isConnected && !windowState.isCleanView {
                ConnectionNoticeHost(onShowLog: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        panels.show(.log)
                    }
                })
                .padding(.top, isFullscreen ? 10 : 12)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }

            // The session's own notice (the device is open in another window) and the refit
            // offer stay until answered; a capture notice can come and go under them.
            if refitOffer.offer != nil || session.sessionNotice != nil || captureManager.notice != nil
                || inputManager.pasteProgress != nil || inputManager.typingSnippetName != nil {
                VStack(alignment: .trailing, spacing: 8) {
                    // A snippet's text is typed as a paste is; its notice stands for both.
                    if let name = inputManager.typingSnippetName {
                        SnippetProgressView(name: name, onStop: { inputManager.stopPaste() })
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if let progress = inputManager.pasteProgress {
                        PasteProgressView(progress: progress, onStop: { inputManager.stopPaste() })
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if let offer = refitOffer.offer {
                        RefitOfferView(
                            offer: offer,
                            isRefitting: refitOffer.isRefitting,
                            onRefit: { refit() },
                            onNotNow: { refitOffer.notNow() }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if let notice = session.sessionNotice {
                        CaptureNoticeView(
                            notice: notice,
                            onShow: { _ in },
                            onDismiss: { session.sessionNotice = nil }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if let notice = captureManager.notice {
                        CaptureNoticeView(
                            notice: notice,
                            onShow: { url in captureManager.revealInFinder(url) },
                            onShowText: { text in session.showRecognizedText(text) },
                            onDismiss: { captureManager.dismissNotice() }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }

            if panels.isAnyOpen {
                Color.black.opacity(0.18)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            panels.close()
                        }
                    }
            }

            // Both panels are mounted only while open. A closed panel used to sit off-screen at
            // full cost: its Picker-heavy body was re-evaluated on every ContentView pass and it
            // leaked SwiftUI observation state each time. Survivable settings state lives in
            // `settingsPanelModel`; the connections list comes from `KVMDeviceManager`.
            if showingSettings {
                WebUISettingsPanel(isPresented: panels.isPresented(.settings), model: settingsPanelModel)
                    .frame(width: panelWidth)
                    .resizablePanel(availableWidth: availablePanelWidth)
                    .transition(.move(edge: .trailing))
            }

            if showingFiles {
                KVMFilesPanel(files: session.files, isPresented: panels.isPresented(.files))
                    .frame(width: panelWidth)
                    .resizablePanel(availableWidth: availablePanelWidth)
                    .transition(.move(edge: .trailing))
            }

            if showingLog {
                ConnectionLogPanel(isPresented: panels.isPresented(.log))
                    .frame(width: panelWidth)
                    .resizablePanel(availableWidth: availablePanelWidth)
                    .transition(.move(edge: .trailing))
            }

            if showingConnections {
                VStack(spacing: 0) {
                    ConnectionsPopoverView(
                        selection: $selectedAddress,
                        selectedDevice: selectedDevice,
                        isConnected: isConnected,
                        scanRow: ScanRowState(progress: kvmDeviceManager.scanProgress),
                        devices: kvmDeviceManager.availableDevices,
                        connectedDeviceName: connection.connectedDevice?.displayName,
                        connectedVia: connection.connectedDevice?.address,
                        videoSize: webRTCManager.videoSize,
                        onScan: {
                            kvmDeviceManager.toggleScan()
                        },
                        onManualConnect: {
                            showingManualConnect = true
                        },
                        onToggleConnection: {
                            toggleConnection()
                        },
                        onConnectVia: { address in
                            guard let device = selectedDevice else { return }
                            connectToDevice(ConnectVia.pick(address, of: device, in: kvmDeviceManager))
                        },
                        onEditSelectedDevice: {
                            guard let device = selectedDevice else { return }
                            let catalog = kvmDeviceManager
                            editingDevice = DeviceEditModel(
                                device: device,
                                alwaysTypesSlowly: inputManager.slowTypingPreferences.alwaysTypesSlowly(deviceID: device.id),
                                tapsWindowsKeyForCommand: inputManager.commandTapPreferences.tapsWindowsKey(deviceID: device.id)
                            ) { address in
                                catalog.owner(of: address, excludingID: device.id)
                            }
                        },
                        onForgetSelectedDevice: {
                            guard let device = selectedDevice else { return }
                            guard device.id.hasPrefix("saved-") else { return }
                            // Forgetting a device another window is connected to would pull it out
                            // from under that session; show where it is open instead.
                            if let other = session.registry?.session(showing: device, excluding: session) {
                                other.bringWindowForward()
                                return
                            }
                            kvmDeviceManager.forgetDevice(device)
                            selectedAddress = nil
                        },
                        onOpenLog: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                panels.show(.log)
                            }
                        }
                    )
                    .frame(width: panelWidth)
                    .background(.ultraThinMaterial)
                    .padding(.top, 8)

                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                // On the container, not the popover: the handle runs the full height of the
                // strip rather than stopping where the Connections card ends.
                .resizablePanel(availableWidth: availablePanelWidth)
                .transition(.move(edge: .trailing))
            }

            // Clean view draws nothing over the video; the top few points move the window.
            if windowState.isCleanView {
                VStack(spacing: 0) {
                    CleanViewDragStrip()
                        .frame(height: CleanViewGeometry.dragStripHeight)
                        .frame(maxWidth: .infinity)
                    Spacer(minLength: 0)
                }
                .ignoresSafeArea(.all, edges: .top)
            }
        }
        // The slide-in/out is driven by these container animations plus each panel's transition,
        // which also covers call sites that flip the flags without `withAnimation`.
        .animation(.easeInOut(duration: 0.2), value: panels.openPanel)
        .animation(.easeInOut(duration: 0.2), value: captureManager.notice)
        .animation(.easeInOut(duration: 0.2), value: session.sessionNotice)
        .animation(.easeInOut(duration: 0.2), value: refitOffer.offer)
        .animation(.easeInOut(duration: 0.2), value: captureManager.isRecording)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: PanelContainerWidthKey.self, value: proxy.size.width)
            }
        )
        .onPreferenceChange(PanelContainerWidthKey.self) { width in
            containerWidth = width
        }
        .environmentObject(fitThisMac)
        // The Fit this Mac sizes need the window; this hands it over as the view goes into it.
        .background(FitThisMacWindowHook(model: fitThisMac))
        .background(WindowAspectRatioSetter(videoSize: webRTCManager.videoSize, windowState: windowState))
        .background(WindowTitleSetter(title: titleDevice?.displayName ?? ConsoleTitle.noDeviceName))
        .background(ConsoleWindowHook(state: windowState))
        .preferredColorScheme(preferredColorScheme)
        .onAppear {
            applyAppAppearance()
            inputManager.setGLKVMClient(connection.glkvmClient)
            // A firmware update reconnects through the Reconnect button's path once the KVM is back,
            // and can search for it when it comes back somewhere else.
            settingsPanelModel.reconnectSession = { reconnect() }
            settingsPanelModel.searchForKVM = { searchForKVM($0) }
            settingsPanelModel.searchChoices = { searchChoices() }
            settingsPanelModel.moveToAddress = { address, connect in moveDevice(to: address, connect: connect) }
            settingsPanelModel.kvmWasReset = { kvmWasReset() }

            updateInputCaptureForUIOverlays()

            // An empty window opens on its Connections panel; one opened for a connect, or
            // already signing in, shows the connect instead.
            if !didAutoOpenConnections, Self.opensConnectionsPanel(
                isConnected: isConnected,
                isConnecting: session.connectingAddress != nil,
                isOpenedToConnect: session.isOpenedToConnect
            ) {
                didAutoOpenConnections = true
                panels.show(.connections)
            }

            // The menu-bar agent can connect a session before its window appears.
            checkRefitOffer()
        }
        .onChange(of: panels.openPanel) { _, _ in
            updateInputCaptureForUIOverlays()
        }
        .onChange(of: captureManager.isSelectingRegion) { _, selecting in
            if selecting {
                // The drag needs the video: close anything covering it and leave OCR mode.
                session.isOCRModeEnabled = false
                withAnimation(.easeInOut(duration: 0.2)) {
                    panels.close()
                }
            }
            updateInputCaptureForUIOverlays()
        }
        .onChange(of: session.isOCRModeEnabled) { _, enabled in
            if enabled {
                captureManager.cancelRegionSelection()
            }
        }
        .onReceive(connection.$glkvmClient) { client in
            inputManager.setGLKVMClient(client)
        }
        .onReceive(connection.$connectedDevice) { device in
            Task { @MainActor in
                if let device {
                    selectedAddress = device.address
                    isConnected = true
                } else {
                    isConnected = false
                    refitOffer.connectionEnded()
                }
            }
        }
        // The refit offer is looked at once per connect, as soon as both the connect and this
        // window's screen are known.
        .onChange(of: session.connectCount) { _, _ in
            checkRefitOffer()
        }
        // A reconnect met a changed certificate and the session ended: ask, as a connect does.
        // Trusting connects again; Cancel leaves the window disconnected.
        .onChange(of: session.certificateChange) { _, change in
            guard let change else { return }
            session.clearCertificateChange()
            certificatePrompt = CertificateChangePrompt(
                device: change.device,
                host: change.host,
                port: change.port,
                fingerprint: change.fingerprint,
                password: nil,
                savePassword: false
            )
        }
        .onChange(of: fitThisMac.areas) { _, _ in
            checkRefitOffer()
        }
        // The KVM's firmware is checked on connect, and every 12 hours while the session stays
        // open, so the gear button and the menu-bar icon show an update without the panel open.
        .task(id: connection.connectedDevice?.id) {
            connection.firmware = nil
            guard connection.connectedDevice != nil else { return }
            while !Task.isCancelled {
                await settingsActions.checkFirmware()
                try? await Task.sleep(for: .seconds(Self.firmwareCheckInterval))
            }
        }
        .onReceive(session.connectionHealth.$phase) { phase in
            switch phase {
            case .reconnecting:
                if streamLostSince == nil { streamLostSince = Date() }
            case .live:
                streamLostSince = nil
                session.kvmSearch = .idle
            case .connecting:
                break
            }
        }
        // No drawing while the window cannot be seen; see `WebRTCManager.setVideoVisible`.
        .onChange(of: windowState.isVisible, initial: true) { _, visible in
            webRTCManager.setVideoVisible(visible)
        }
        .onChange(of: settingsPanelModel.currentEdid) { _, hex in
            refitOffer.deviceEdidChanged(to: hex, fitThisMac: fitThisMac)
        }
        .onReceive(session.copyModeRequests) { _ in
            Task { @MainActor in
                session.isOCRModeEnabled.toggle()
            }
        }
        .onReceive(session.recognizedTextRequests) { text in
            captureManager.dismissNotice()
            selectedText = text
            isShowingOCRResult = true
        }
        .onChange(of: appAppearance) { _, _ in
            applyAppAppearance()
        }
        .sheet(isPresented: $isShowingOCRResult) {
            OCRResultView(selectedText: $selectedText)
        }
        .sheet(isPresented: $captureManager.isTimeLapseSheetShown) {
            TimeLapseSheet(
                deviceName: captureManager.timeLapseDeviceName,
                settings: captureManager.timeLapseSettings,
                hasCaptureRegion: captureManager.captureRegion != nil,
                recordingsFolder: captureManager.recordingsFolder,
                screenshotsFolder: captureManager.screenshotsFolder,
                onCancel: { captureManager.isTimeLapseSheetShown = false },
                onStart: { settings in _ = captureManager.startTimeLapse(settings) }
            )
        }
        .sheet(isPresented: $showingManualConnect) {
            ManualConnectSheet(
                isPresented: $showingManualConnect,
                hostPort: $manualHostPort,
                port: $manualPort,
                password: $manualPassword,
                savePassword: $manualSavePassword,
                onConnect: { password in
                    manualConnect(password: password)
                }
            )
        }
        .sheet(item: $editingDevice) { model in
            DeviceEditSheet(
                model: model,
                onSave: { nickname, addresses in
                    // The entry as it is now: a connect may have saved it while the sheet was open.
                    let current = kvmDeviceManager.availableDevices.first { $0.id == model.device.id }
                        ?? kvmDeviceManager.device(at: model.device.address)
                        ?? model.device
                    if let saved = kvmDeviceManager.saveEdits(of: current, nickname: nickname, addresses: addresses) {
                        selectedAddress = saved.address
                        // By the saved id: a device saved by this Save has just been given one.
                        inputManager.slowTypingPreferences.setAlwaysTypesSlowly(model.alwaysTypesSlowly, deviceID: saved.id)
                        inputManager.commandTapPreferences.setTapsWindowsKey(model.tapsWindowsKeyForCommand, deviceID: saved.id)
                    }
                    editingDevice = nil
                },
                onCancel: {
                    editingDevice = nil
                }
            )
        }
        .sheet(isPresented: $showingPasswordPrompt) {
            PasswordPromptSheet(
                isPresented: $showingPasswordPrompt,
                password: $pendingPassword,
                savePassword: $pendingSavePassword,
                asksForCode: pendingAsksForCode,
                hasSavedPassword: pendingPasswordDevice.map { kvmDeviceManager.savedPassword(for: $0) != nil } ?? false,
                onCancel: {
                    pendingPasswordDevice = nil
                },
                onConnect: { password, code in
                    if let device = pendingPasswordDevice {
                        connectToDevice(
                            device,
                            password: password.isEmpty ? nil : password,
                            savePassword: pendingSavePassword,
                            twoFactorCode: code
                        )
                    }
                    pendingPasswordDevice = nil
                }
            )
        }
        // Power › Wake Target › Edit Wake List….
        .modifier(PowerPresentations(power: session.power, kvmName: connection.connectedDevice?.displayName ?? "The KVM"))
        .alert(
            "Paste \((inputManager.pendingLargePaste?.characterCount ?? 0).formatted()) characters?",
            isPresented: Binding(
                get: { inputManager.pendingLargePaste != nil },
                set: { if !$0 { inputManager.cancelLargePaste() } }
            )
        ) {
            Button("Paste") { inputManager.confirmLargePaste() }
            Button("Cancel", role: .cancel) { inputManager.cancelLargePaste() }
        } message: {
            Text("The KVM types them one key at a time, which takes at least "
                + InputManager.typingTimeDescription(characters: inputManager.pendingLargePaste?.characterCount ?? 0)
                + ". Stop in the window ends it.")
        }
        .alert(
            "Connection Failed",
            isPresented: Binding(
                get: { connectionErrorMessage != nil },
                set: { if !$0 { connectionErrorMessage = nil } }
            )
        ) {
            Button("OK") {
                connectionErrorMessage = nil
            }
        } message: {
            Text(connectionErrorMessage ?? "")
        }
        .alert(
            linkPrompt?.title ?? "",
            isPresented: Binding(
                get: { linkPrompt != nil },
                set: { if !$0 { linkPrompt = nil } }
            ),
            presenting: linkPrompt
        ) { prompt in
            Button(DeviceLinkPrompt.keepTitle, role: .cancel) {
                session.answerLink(prompt, .keepSeparate)
                linkPrompt = nil
            }
            Button(DeviceLinkPrompt.addTitle) {
                switch session.answerLink(prompt, .addAddress) {
                case .linked(let linked), .openElsewhere(let linked, _):
                    // Open elsewhere: this window is disconnected now, with the device still
                    // chosen in it and a notice saying where it is open.
                    selectedAddress = linked.address
                case .unchanged:
                    break
                }
                linkPrompt = nil
            }
        } message: { prompt in
            Text(prompt.message)
        }
        .alert(
            "Certificate Changed",
            isPresented: Binding(
                get: { certificatePrompt != nil },
                set: { if !$0 { certificatePrompt = nil } }
            ),
            presenting: certificatePrompt
        ) { prompt in
            Button("Cancel", role: .cancel) {
                certificatePrompt = nil
            }
            Button("Trust New Certificate", role: .destructive) {
                kvmDeviceManager.trustNewCertificate(host: prompt.host, port: prompt.port)
                certificatePrompt = nil
                connectToDevice(prompt.device, password: prompt.password, savePassword: prompt.savePassword)
            }
        } message: { prompt in
            Text(prompt.message)
        }
        // Four groups: the session (where the video comes from, window size), capture, OCR, and
        // tools (log, settings). On macOS 26 each group is one glass pill and a pop-up button
        // always gets a pill of its own, so the groups are fenced with fixed spacers — the
        // capture pills (buttons, mode pop-up, elapsed time) then sit closer to each other than
        // to the neighbours. OCR (OCR selection, then Copy Text from Area) is in the middle: it
        // records nothing, so it does not belong with capture, and it acts on the video rather
        // than the app, so it does not belong with tools. The toolbar stays in full screen, hidden
        // with the menu bar until the pointer pushes to the top (`FullScreenPresentation`).
        .toolbar {
            // The title, drawn here in place of the window's own, which is plain text and hidden
            // (`WindowTitleSetter`). Clean view hides it with the toolbar.
            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .navigation) { consoleTitle }
                    .sharedBackgroundVisibility(.hidden)
                // The system title, now hidden, was what pushed the buttons to the right edge;
                // without it they line up after the drawn title, so a flexible space does it.
                ToolbarSpacer(.flexible)
            }
            if !Self.toolbarHasGlass {
                ToolbarItem(placement: .navigation) { consoleTitle }
            }

            ToolbarItemGroup(placement: .automatic) {
                Button(action: { togglePanel(.connections) }) {
                    Image(systemName: "personalhotspot")
                        .consoleControlIcon()
                }
                .help("Connections")

                ViewOnlyToggle(isConnected: isConnected)

                Button(action: { fitWindowToGuest() }) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .consoleControlIcon()
                }
                // In full screen the screen sets the window's size.
                .disabled(webRTCManager.videoSize == nil || isFullscreen)
                .help("Fit window to guest")
            }

            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed)
            }

            // The sound: the speaker mutes, the arrow opens the volume slider. One pill of its own.
            ToolbarItemGroup(placement: .automatic) {
                PlaybackMuteButton(level: session.playbackLevel, audio: webRTCManager.audioPreferences, isConnected: isConnected)
                PlaybackVolumeButton(
                    level: session.playbackLevel,
                    audio: webRTCManager.audioPreferences,
                    isConnected: isConnected,
                    deviceName: connection.connectedDevice?.displayName
                )
            }

            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed)
            }

            // Region first: it frames what the next two capture; the mode pop-up belongs to
            // the record button, so it stays next to it.
            ToolbarItemGroup(placement: .automatic) {
                CaptureRegionToggle(isConnected: isConnected)

                ScreenshotButton()

                RecordingButton()

                RecordingModePicker()

                if captureManager.isRecording {
                    RecordingElapsedLabel(clock: captureManager.clock)
                }

                if let timeLapse = captureManager.timeLapse {
                    TimeLapseStatusButton(timeLapse: timeLapse, onStop: { captureManager.stopTimeLapse() })
                }
            }

            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed)
            }

            // OCR gets an island of its own: OCR selection, then Copy Text from Area. It belongs
            // to neither neighbour: it records nothing, and it acts on the video rather than on
            // the app.
            ToolbarItemGroup(placement: .automatic) {
                OCRSelectionToggle(isConnected: isConnected)

                OCRSnippetButton()
            }

            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed)
            }

            ToolbarItemGroup(placement: .automatic) {
                Button(action: { togglePanel(.files) }) {
                    KVMFilesToolbarIcon()
                }
                .disabled(!isConnected)
                .help("Files on the KVM")

                ConnectionLogToolbarButton(action: { togglePanel(.log) })

                Button(action: { togglePanel(.settings) }) {
                    KVMPanelGearIcon()
                }
                .disabled(!isConnected)
                .help(connection.firmware?.isUpdateAvailable == true ? "Settings: a firmware update is available" : "Settings")
            }
        }
    }

    /// The steps are the session's (`ConsoleSession.connect`), shared with the menu-bar agent;
    /// what this window adds is how each outcome is shown.
    private func connectToDevice(_ device: KVMDevice, password: String? = nil, savePassword: Bool = false, twoFactorCode: String? = nil) {
        // Before the connect saves it: the saved device the address belonged to, if any.
        let savedBefore = kvmDeviceManager.savedDevice(containing: device.address)
        Task { @MainActor in
            let outcome = await session.connect(to: device, password: password, savePassword: savePassword, twoFactorCode: twoFactorCode) { connected in
                selectedAddress = connected.address
                isConnected = true
                panels.closeIfOpen(.connections)
            }
            show(outcome, connecting: device, password: password, savePassword: savePassword, savedBefore: savedBefore)
        }
    }

    /// Search for KVM: the KVM stopped answering where it was (a firmware update, a new DHCP
    /// lease), so look for its certificate on this Mac's networks. Found, its saved device takes
    /// the new address and this window connects there, through the connect path, so a password
    /// prompt shows as for any connect.
    private func searchForKVM(_ options: KVMDeviceManager.MovedDeviceSearchOptions) {
        guard session.kvmSearch != .searching else { return }
        guard let (saved, last) = searchTarget else {
            session.kvmSearch = .failed("Only a saved KVM can be searched for. Use Scan in the Connections panel.")
            return
        }
        session.kvmSearch = .searching
        Task { @MainActor in
            switch await kvmDeviceManager.searchForMoved(saved, lastAddress: last, options: options) {
            case .found(let address, let pin):
                guard let moved = kvmDeviceManager.relocate(saved, to: address, pin: pin) else {
                    session.kvmSearch = .failed("Found \(saved.displayName) at \(address.labelWithTag), but couldn't save the address.")
                    return
                }
                session.kvmSearch = .found(address)
                connectToDevice(moved.via(address))
            case .notFound(let searched):
                session.kvmSearch = .failed("\(saved.displayName) wasn't found. Searched \(searched.joined(separator: "; ")). Check that it's on, then search again.")
            case .nothingToSearch:
                session.kvmSearch = .failed("Nothing to search: tick at least one place to look.")
            case .noCertificateOnRecord:
                session.kvmSearch = .failed("Overlook has no certificate on record for \(saved.displayName), so it can't tell which KVM it is. Use Scan in the Connections panel.")
            }
        }
    }

    /// After the KVM panel gave the KVM a new static address: the saved device takes it, held
    /// to the device's pin, and when the window was connected through the old one it connects
    /// to the new one once the KVM has had a moment to move.
    private func moveDevice(to address: DeviceAddress, connect: Bool) {
        guard let (saved, last) = searchTarget,
              let pin = ([last] + saved.addresses).lazy.compactMap({ kvmDeviceManager.trustStore.pinnedFingerprint(host: $0.host, port: $0.port) }).first,
              let moved = kvmDeviceManager.relocate(saved, to: address, pin: pin) else { return }
        guard connect else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            connectToDevice(moved.via(address))
        }
    }

    /// After a factory reset from the KVM panel.
    private func kvmWasReset() {
        guard let device = connection.connectedDevice else { return }
        let saved = kvmDeviceManager.savedDevice(containing: device.address) ?? device
        session.disconnect()
        kvmDeviceManager.forgetSignInAndCertificate(of: saved)
        session.sessionNotice = CaptureManager.Notice(
            title: "\(saved.displayName) is resetting to factory settings.",
            detail: "Set it up again in its web page, then connect. Overlook will ask for its new password and remember its new certificate.",
            fileURL: nil,
            isError: false,
            systemImage: "arrow.counterclockwise"
        )
    }

    /// The saved device a search looks for, and the address it was last reached at.
    private var searchTarget: (KVMDevice, DeviceAddress)? {
        guard let device = connection.connectedDevice ?? selectedDevice,
              let saved = kvmDeviceManager.savedDevice(containing: device.address) else { return nil }
        return (saved, device.address)
    }

    private func searchChoices() -> KVMDeviceManager.MovedDeviceSearchChoices? {
        searchTarget.map { kvmDeviceManager.searchChoices(for: $0.0, lastAddress: $0.1) }
    }

    /// The video's Reconnect button. A device that has forgotten the session's token (kvmd was
    /// restarted) signs in again through the connect path, and its outcome shows here as a
    /// connect's does: a password prompt when no saved password works.
    private func reconnect() {
        guard let device = connection.connectedDevice else { return }
        let savedBefore = kvmDeviceManager.savedDevice(containing: device.address)
        Task { @MainActor in
            // A changed certificate shows through `session.certificateChange`.
            if case .signedInAgain(let outcome) = await session.reconnect(reason: "Reconnect button") {
                show(outcome, connecting: device, password: nil, savePassword: false, savedBefore: savedBefore)
            }
        }
    }

    /// How this window shows a connect's outcome.
    private func show(
        _ outcome: ConsoleSession.ConnectOutcome,
        connecting device: KVMDevice,
        password: String?,
        savePassword: Bool,
        savedBefore: KVMDevice?
    ) {
        switch outcome {
        case .connected(let connected, let streamError):
            // A stream that failed to come up is in the log; the API connection stands. One
            // that cannot come up in the device's video mode says so here as well.
            if streamError is NativeWebRTCVideoModeError {
                connectionErrorMessage = NativeWebRTCVideoModeError.message
                return
            }
            linkPrompt = DeviceLinkPrompt.after(
                connecting: connected,
                savedBefore: savedBefore,
                catalog: kvmDeviceManager
            )
        case .needsPassword:
            pendingPasswordDevice = device
            pendingAsksForCode = false
            showingPasswordPrompt = true
        case .needsTwoFactorCode:
            pendingPasswordDevice = device
            pendingAsksForCode = true
            showingPasswordPrompt = true
        case .certificateChanged(let host, let port, let fingerprint):
            isConnected = false
            certificatePrompt = CertificateChangePrompt(
                device: device,
                host: host,
                port: port,
                fingerprint: fingerprint,
                password: password,
                savePassword: savePassword
            )
        case .failed(let error):
            isConnected = false
            connectionErrorMessage = ConnectVia.failureMessage(
                address: device.address,
                deviceHasOtherAddresses: device.addresses.contains { $0 != device.address },
                error: error
            )
        case .openElsewhere(let other):
            // One window per device: this one stays disconnected.
            other.bringWindowForward()
        case .cancelled:
            break
        }
    }

    private func manualConnect(password submittedPassword: String) {
        let address: DeviceAddress
        switch AddressInput.parse(manualHostPort, port: manualPort) {
        case .success(let parsed):
            address = parsed
        case .failure(let problem):
            connectionErrorMessage = problem.message
            return
        }

        // An address of a saved device connects as that device; any other gets a manual entry.
        let device = kvmDeviceManager.device(forTyped: address)

        selectedAddress = device.address

        let password = submittedPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        connectToDevice(device, password: password.isEmpty ? nil : password, savePassword: manualSavePassword)
    }

    private func toggleConnection() {
        if isConnected {
            session.disconnect()
            isConnected = false
            panels.show(.connections)
        } else if let device = selectedDevice {
            // The device's last-used address, or its first; one attempt, no fallback.
            connectToDevice(ConnectVia.plainConnect(device))
        }
    }
    
    /// Whether a window opens its Connections panel as it appears: only when it has nothing to
    /// show, neither a connection nor a connect under way or about to start.
    static func opensConnectionsPanel(isConnected: Bool, isConnecting: Bool, isOpenedToConnect: Bool) -> Bool {
        !isConnected && !isConnecting && !isOpenedToConnect
    }

    /// How often a connected KVM is asked again whether GL.iNet offers newer firmware.
    static let firmwareCheckInterval: TimeInterval = 12 * 60 * 60

    /// The settings panel's behaviour, for the refit offer, which applies its EDID the way the
    /// panel's EDID menu does.
    private var settingsActions: WebUISettingsActions {
        WebUISettingsActions(
            model: settingsPanelModel,
            webRTCManager: webRTCManager,
            inputManager: inputManager,
            connection: connection,
            fitThisMac: fitThisMac
        )
    }

    /// Reads the device's EDID for the refit offer after a connect not yet looked at.
    private func checkRefitOffer() {
        let connect = session.connectCount
        guard connect > refitOffer.checkedConnect,
              let device = connection.connectedDevice,
              let client = connection.glkvmClient else { return }
        let model = refitOffer
        let fitThisMac = fitThisMac
        Task { @MainActor in
            await model.check(connect: connect, device: device, client: client, fitThisMac: fitThisMac)
        }
    }

    /// Refit for this Mac. The EDID menu shows the result; when the device refused it, the
    /// settings panel opens on the error, which is where the menu's errors are shown.
    private func refit() {
        let actions = settingsActions
        Task { @MainActor in
            let applied = await refitOffer.refit(with: actions)
            if !applied {
                withAnimation(.easeInOut(duration: 0.2)) {
                    panels.show(.settings)
                }
            }
        }
    }

    /// Only one panel can be open at a time — `PanelPresentation` holds a single optional, so
    /// that is a property of the state rather than something each button has to arrange.
    @MainActor
    private func togglePanel(_ panel: PanelPresentation.Panel) {
        withAnimation(.easeInOut(duration: 0.2)) {
            panels.toggle(panel)
        }
    }

    /// Fit window to guest: this window, never whichever happens to be key.
    @MainActor
    private func fitWindowToGuest() {
        windowState.fitToGuest(videoSize: webRTCManager.videoSize)
    }

    /// Pauses input to the target while a panel or a drag overlay covers the video; the rules are
    /// the session's (`ConsoleSession.syncInputCaptureWithOverlays`), so they can be tested.
    @MainActor
    private func updateInputCaptureForUIOverlays() {
        session.syncInputCaptureWithOverlays()
    }
}

/// A device presented a certificate other than the one pinned on first connection.
private struct CertificateChangePrompt: Identifiable {
    let device: KVMDevice
    let host: String
    let port: Int
    let fingerprint: String
    /// Password (and whether to save it) from the attempt that hit the mismatch, so the retry
    /// after trusting does not prompt again.
    let password: String?
    let savePassword: Bool

    var id: String { "\(host):\(port):\(fingerprint)" }

    var message: String {
        "\(host):\(port) presented a certificate that does not match the one recorded when you first connected.\n\n"
            + "New fingerprint (SHA-256):\n\(DeviceTrustStore.display(fingerprint))\n\n"
            + "If you reset or re-flashed the KVM, trust the new certificate. Otherwise stop here — the connection may be intercepted."
    }
}

struct WindowAspectRatioSetter: NSViewRepresentable {
    let videoSize: CGSize?
    /// The window's state, for clean view: the video fills the whole window there.
    let windowState: ConsoleWindowState

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    /// The window is configured, and the coordinator joins its delegate, as soon as the view is
    /// in it (`viewDidMoveToWindow`). This used to wait for an `updateNSView` that found the
    /// window, which only came once a video size arrived; until then the full-screen chrome swap
    /// had no one to do it.
    func makeNSView(context: Context) -> WindowHookView {
        let view = WindowHookView(frame: .zero)
        let coordinator = context.coordinator
        view.onWindow = { window in
            guard let window else { return }
            Task { @MainActor in
                coordinator.configure(window)
            }
        }
        return view
    }

    static func dismantleNSView(_ nsView: WindowHookView, coordinator: Coordinator) {
        coordinator.detach()
    }

    func updateNSView(_ nsView: WindowHookView, context: Context) {
        context.coordinator.windowState = windowState
        guard let window = nsView.window ?? context.coordinator.window else { return }

        guard let videoSize, videoSize.width > 0, videoSize.height > 0 else {
            if context.coordinator.lastAspect != nil {
                context.coordinator.lastAspect = nil
                context.coordinator.didInitialResizeForAspect = false
                context.coordinator.videoAspect = nil
            }
            return
        }

        let aspect = NSSize(width: videoSize.width, height: videoSize.height)
        if let last = context.coordinator.lastAspect {
            let dw = abs(last.width - aspect.width)
            let dh = abs(last.height - aspect.height)
            if dw < 1, dh < 1 {
                return
            }
        }

        context.coordinator.lastAspect = aspect
        context.coordinator.videoAspect = Double(aspect.width / aspect.height)

        if context.coordinator.didInitialResizeForAspect == false {
            context.coordinator.didInitialResizeForAspect = true

            // The window takes the video's shape once, when the first video size arrives: same
            // width and top-left corner, never past the screen's visible frame, and not at all
            // while the window fills the screen (it stays filled, the video letterboxed).
            let currentLayout = context.coordinator.videoAreaSize(of: window)
            let chrome = NSSize(
                width: window.frame.width - currentLayout.width,
                height: window.frame.height - currentLayout.height
            )
            if let newFrame = VideoAspectSizing.reshaped(
                frame: window.frame,
                chrome: chrome,
                aspect: Double(aspect.width / aspect.height),
                visibleFrame: window.screen?.visibleFrame
            ) {
                DispatchQueue.main.async {
                    window.setFrame(newFrame, display: true)
                }
            }
        }
    }

    /// Keeps resizes to the video's aspect ratio, and asks for the full-screen presentation
    /// (`FullScreenPresentation`), through the window's `WindowDelegateInterposer`, which
    /// `ConsoleWindowAttachment` registers with too.
    @MainActor
    final class Coordinator: NSObject {
        var lastAspect: NSSize?
        var didInitialResizeForAspect: Bool = false

        weak var window: NSWindow?
        var videoAspect: Double?
        weak var windowState: ConsoleWindowState?

        /// The part of the window the video fills, which the aspect ratio applies to.
        func videoAreaSize(of window: NSWindow) -> NSSize {
            windowState?.videoAreaSize(of: window) ?? window.contentLayoutRect.size
        }

        /// A plain title bar with the toolbar under it, and the delegate calls. The chrome is the
        /// same in full screen: the toolbar stays, and hides with the menu bar there. A window
        /// already in full screen (restored that way) gets the plain chrome when it leaves.
        func configure(_ window: NSWindow) {
            guard self.window !== window else { return }
            if !window.styleMask.contains(.fullScreen) {
                applyWindowedChrome(window: window)
            }
            attach(to: window)
        }

        func attach(to window: NSWindow) {
            if self.window === window {
                return
            }
            self.window = window
            WindowDelegateInterposer.install(on: window).register(self)
        }

        /// The view has gone from the window; the delegate calls stop with it.
        func detach() {
            guard let window else { return }
            WindowDelegateInterposer.installed(on: window)?.unregister(self)
        }

        /// An opaque title bar, with the content below it rather than under it.
        func applyWindowedChrome(window: NSWindow) {
            window.titlebarAppearsTransparent = false
            window.styleMask.remove(.fullSizeContentView)
        }

        private func adjustFrameToVideoAspect(window: NSWindow) {
            guard let aspect = videoAspect, aspect.isFinite, aspect > 0 else { return }

            let currentLayout = videoAreaSize(of: window)
            let chrome = NSSize(
                width: window.frame.width - currentLayout.width,
                height: window.frame.height - currentLayout.height
            )
            guard let newFrame = VideoAspectSizing.reshaped(
                frame: window.frame,
                chrome: chrome,
                aspect: aspect,
                visibleFrame: window.screen?.visibleFrame
            ) else { return }
            window.setFrame(newFrame, display: true, animate: false)
        }
    }
}

extension WindowAspectRatioSetter.Coordinator: WindowDelegateParticipant {
    /// Holds an edge drag to the video's shape. Every other resize keeps its size: macOS filling
    /// or tiling the window and Zoom (they go through `setFrame(_:display:animate:)`, which asks
    /// this too), and the frames Overlook sets itself. See `VideoAspectSizing`.
    func window(_ sender: NSWindow, willResizeTo frameSize: NSSize) -> NSSize {
        guard let aspect = videoAspect else { return frameSize }

        let currentFrame = sender.frame.size
        let currentLayout = videoAreaSize(of: sender)
        let chrome = NSSize(
            width: currentFrame.width - currentLayout.width,
            height: currentFrame.height - currentLayout.height
        )

        // SwiftUI's own delegate is asked after this, with the result, by the interposer.
        return VideoAspectSizing.resize(
            proposed: frameSize,
            current: currentFrame,
            chrome: chrome,
            aspect: aspect,
            isLiveResize: sender.inLiveResize,
            visibleSize: sender.screen?.visibleFrame.size
        )
    }

    /// The toolbar stays in full screen and hides with the menu bar.
    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposed: NSApplication.PresentationOptions) -> NSApplication.PresentationOptions {
        FullScreenPresentation.options(proposed: proposed)
    }

    func windowDidExitFullScreen(for window: NSWindow) {
        applyWindowedChrome(window: window)

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.adjustFrameToVideoAspect(window: window)
        }
    }
}

/// Keeps the window's own title the plain device name (or "Overlook") for the Window menu, Mission
/// Control and a meeting app's window picker, and keeps it hidden: `ConsoleTitleView` draws the
/// title in the toolbar, with the connection's dot and note, which a window title cannot show.
private struct WindowTitleSetter: NSViewRepresentable {
    let title: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    /// The first title is set as the view goes into the window, not on a later pass that may not
    /// come until the title changes.
    func makeNSView(context: Context) -> WindowHookView {
        let view = WindowHookView(frame: .zero)
        let coordinator = context.coordinator
        coordinator.title = title
        view.onWindow = { window in
            guard let window else { return }
            DispatchQueue.main.async {
                coordinator.window = window
                coordinator.apply()
            }
        }
        return view
    }

    func updateNSView(_ nsView: WindowHookView, context: Context) {
        let coordinator = context.coordinator
        coordinator.title = title
        if let window = nsView.window {
            coordinator.window = window
        }
        DispatchQueue.main.async {
            coordinator.apply()
        }
    }

    @MainActor
    final class Coordinator {
        var title = ""
        weak var window: NSWindow?

        func apply() {
            guard let window else { return }
            if window.title != title {
                window.title = title
            }
            // Compare before writing: an unconditional set here relaid out the titlebar on every
            // pass. Hidden in and out of full screen; clean view saves and puts back this state.
            if window.titleVisibility != .hidden {
                window.titleVisibility = .hidden
            }
        }
    }
}

/// The Connections panel's scan row, worked out from the catalog's scan progress: the button's
/// label and whether it can be pressed, and while a scan runs, the bar, the network being swept,
/// what the scan is waiting on, and the KVMs found so far.
struct ScanRowState: Equatable {
    static let scanTitle = "Scan"
    static let cancelTitle = "Cancel scan"

    /// The running scan's progress (`KVMDeviceManager.scanProgress`); nil while idle.
    let progress: ScanProgress?

    var isScanning: Bool { progress != nil }

    /// Scan while idle; Cancel scan while scanning, which stops the scan.
    var buttonTitle: String { isScanning ? Self.cancelTitle : Self.scanTitle }

    /// Pressable in both states: Scan starts a scan, Cancel scan stops it.
    var isButtonEnabled: Bool { true }

    /// The bar's value, 0 to 1; nil while idle.
    var fraction: Double? { progress?.fraction }

    /// The network being swept and how far through it the sweep is: "Checking 192.168.0.0/24:
    /// 118 of 253", or "Checked …" once every network is done. Nil while idle.
    var networkLine: String? {
        guard let progress else { return nil }
        guard let network = progress.currentNetwork else { return "Scanning Bonjour services only…" }
        let verb = network.isFinished ? "Checked" : "Checking"
        return "\(verb) \(network.cidr): \(network.done) of \(network.total)"
    }

    /// What the scan is waiting on, and how many KVMs it has found: "Connecting to each address ·
    /// found 2 so far". Nil while idle.
    var stageLine: String? {
        guard let progress else { return nil }
        let stage: String
        switch progress.stage {
        case .connecting:
            stage = "Connecting to each address"
        case .checking(let ports):
            stage = ports == 1 ? "Checking 1 open port for a KVM" : "Checking \(ports) open ports for a KVM"
        case .bonjour:
            stage = "Waiting for Bonjour"
        }
        return "\(stage) · found \(progress.found.count) so far"
    }

    /// The KVMs found so far, in the order found; empty while idle.
    var found: [ScanProgress.Found] { progress?.found ?? [] }
}

struct ConnectionsPopoverView: View {
    /// The chosen device, by address rather than as the list entry itself. Connecting saves a
    /// device under a new id (`manual-…` or `scanned-…` becomes `saved-…`) and re-sorts the list;
    /// a selection held as the entry, which compares by id, then matched nothing — in every other
    /// window showing the list as well as the one that connected.
    @Binding var selection: DeviceAddress?
    /// The catalog's current entry at `selection`.
    let selectedDevice: KVMDevice?

    let isConnected: Bool
    /// The Scan / Cancel scan button and the caption under it.
    let scanRow: ScanRowState
    let devices: [KVMDevice]
    let connectedDeviceName: String?
    /// The address the session is connected through.
    let connectedVia: DeviceAddress?

    /// Guest resolution, forwarded to the stats section. Telemetry itself is not passed in:
    /// `HIDRoundTripLabel`, `SessionHistoryLabel` and `StreamStatsSection` observe it themselves, so this body
    /// does not re-evaluate on every tick.
    let videoSize: CGSize?

    /// Scan when idle, Cancel scan while scanning.
    let onScan: () -> Void
    let onManualConnect: () -> Void
    let onToggleConnection: () -> Void
    /// An address picked from the Connect menu.
    let onConnectVia: (DeviceAddress) -> Void
    let onEditSelectedDevice: () -> Void
    let onForgetSelectedDevice: () -> Void
    let onOpenLog: () -> Void

    /// The Connect menu's rows, as one value that changes whenever any of them does.
    private var connectMenuIdentity: String {
        guard let selectedDevice else { return "none" }
        return ([selectedDevice.id] + ConnectVia.items(for: selectedDevice).map(\.title)).joined(separator: "|")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connections")
                .font(.headline)

            // Each device by its nickname, with its address after it; the address alone for a
            // device without one.
            DevicePopUpButton(devices: devices, selectedID: selectedDevice?.id) { device in
                selection = device?.address
            }
            .frame(maxWidth: .infinity)

            // Actions on the selected device. Selecting a device does not connect to it; this
            // row makes that second step visible (it used to be an unlabeled header icon).
            HStack {
                if isConnected {
                    Button("Disconnect") { onToggleConnection() }
                } else {
                    // Connect goes through the last-used address; the arrow lists every address.
                    Menu {
                        Section(ConnectVia.menuTitle) {
                            ForEach(selectedDevice.map(ConnectVia.items) ?? [], id: \.address) { item in
                                Toggle(isOn: Binding(
                                    get: { item.isLastUsed },
                                    set: { _ in onConnectVia(item.address) }
                                )) {
                                    Text(item.title)
                                }
                            }
                        }
                    } label: {
                        Text("Connect")
                    } primaryAction: {
                        onToggleConnection()
                    }
                    .fixedSize()
                    .disabled(selectedDevice == nil)
                    // A new identity whenever the rows change: AppKit keeps the menu it built
                    // for the first device chosen otherwise.
                    .id(connectMenuIdentity)
                }

                // Editable while connected: changing the addresses does not disconnect.
                Button("Edit…") { onEditSelectedDevice() }
                    .disabled(selectedDevice == nil)

                Button("Forget") { onForgetSelectedDevice() }
                    .disabled(isConnected || selectedDevice?.id.hasPrefix("saved-") != true)

                Spacer()
            }

            Divider()

            // Ways to add devices to the list.
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Button { onScan() } label: {
                        // Both labels are always laid out, so the button is as wide as the wider
                        // one ("Cancel scan") in both states and nothing beside it moves; only
                        // the active one is visible, and only it is read out.
                        ZStack {
                            Text(ScanRowState.scanTitle)
                                .opacity(scanRow.isScanning ? 0 : 1)
                                .accessibilityHidden(scanRow.isScanning)
                            Text(ScanRowState.cancelTitle)
                                .opacity(scanRow.isScanning ? 1 : 0)
                                .accessibilityHidden(!scanRow.isScanning)
                        }
                    }
                    .accessibilityLabel(scanRow.buttonTitle)
                    .disabled(!scanRow.isButtonEnabled)

                    Button("Manual Connect…") { onManualConnect() }

                    Spacer()
                }

                if let fraction = scanRow.fraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .controlSize(.small)

                    // One line each, so a long line truncates rather than wrapping.
                    VStack(alignment: .leading, spacing: 2) {
                        Text(scanRow.networkLine ?? "")
                            .font(.caption.monospacedDigit())
                        Text(scanRow.stageLine ?? "")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                    .lineLimit(1)
                    .truncationMode(.tail)

                    // Each KVM as it is found: a saved device by its name, a new one by its own
                    // name or address.
                    ForEach(scanRow.found, id: \.key) { kvm in
                        HStack {
                            Text(kvm.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(kvm.isSaved ? "Saved" : "New")
                                .foregroundColor(.secondary)
                        }
                        .font(.caption)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text(connectedDeviceName ?? (selectedDevice?.displayName ?? "No Device"))
                    .font(.caption)

                HStack {
                    Text(isConnected ? (connectedVia.map { ConnectVia.statusText(connectedThrough: $0) } ?? "Connected") : "Disconnected")
                        .font(.caption)
                        .foregroundColor(isConnected ? .green : .red)

                    Spacer()

                    HIDRoundTripLabel()
                        .foregroundColor(.secondary)
                }

                TargetPowerLabel()

                SessionHistoryLabel()
            }

            StreamStatsSection(videoSize: videoSize)

            ConnectionLogSummary(onOpenLog: onOpenLog)
        }
        .padding(14)
    }
}

#Preview {
    let kvmDeviceManager = KVMDeviceManager()
    return ContentView()
        .consoleSession(ConsoleSession(catalog: kvmDeviceManager))
        .environmentObject(kvmDeviceManager)
}


/// Carries the panel container's width up from a zero-cost background reader.
private struct PanelContainerWidthKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
