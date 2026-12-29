// swiftlint:disable line_length
import SwiftUI
import AppKit

/// Behaviour for the settings panel: loading remote config, debounced applies, EDID pushes,
/// streamer draft commits, and the `GLKVMSystemConfig` bindings the section views drive.
///
/// Ticket 05: `WebUISettingsPanel` was split into per-section subviews, and every section needs the
/// same load/apply/binding logic. Rather than threading a dozen closures through each section, the
/// behaviour lives here in one small value type that just holds references (the panel model plus
/// the three environment managers). Constructing it is free, and the section views can stay narrow.
///
/// Isolation matches the original panel methods exactly: `WebUISettingsPanel` conformed to `View`,
/// which inferred `@MainActor` for the whole type, so the methods that lived there were already
/// main-actor isolated. This type is explicitly `@MainActor` for the same reason — the `async`
/// device calls it awaits are `nonisolated`, so they still run off the main thread.
@MainActor
struct WebUISettingsActions {
    typealias StreamerField = WebUISettingsPanelModel.StreamerField

    let model: WebUISettingsPanelModel
    let webRTCManager: WebRTCManager
    let inputManager: InputManager
    let connection: SessionConnection
    /// The window's Fit this Mac sizes and mode; nil where there is no window (most tests).
    var fitThisMac: FitThisMacModel? = nil
    /// How a Wi-Fi join waits for the KVM to report its new network. Tests shorten it.
    var wifiJoinTiming = WiFiJoinTiming.standard

    /// Resolution presets offered by the streamer resolution picker. `static` so the binding's
    /// getter does not rebuild a `Set` on every evaluation.
    static let streamerResolutionPresets: Set<String> = ["1920x1080", "1600x900", "1280x720", "1024x768"]

    var streamerFeatures: GLKVMStreamerState.Features? { model.streamerState?.features }
    var streamerLimits: GLKVMStreamerState.Limits? { model.streamerState?.limits }

    // MARK: - Focus mirroring

    /// The streamer text fields own a `@FocusState` (which cannot live in an `ObservableObject`);
    /// they mirror it here so the apply/sync logic can keep honouring "don't clobber what the user
    /// is typing" exactly as it did when the focus state lived on the panel view itself.
    func setFocusedStreamerField(_ field: StreamerField?) {
        model.focusedStreamerField = field
    }
}

/// Loading and applying remote device state.
extension WebUISettingsActions {
    // MARK: - Load

    func load() async {
        guard let client = connection.glkvmClient else {
            await MainActor.run {
                model.config = nil
                model.keymaps = nil
                model.streamerState = nil
                connection.firmware = nil
                model.systemTime = nil
                model.hostname = nil
                model.networkConfig = nil
                model.wifi = nil
                model.resetWiFiSetup()
                model.currentEdid = ""
                model.selectedEdidOption = EDIDCatalog.customOptionID
                model.customEdidDraft = ""
                model.selectedVideoQualityPreset = 1
            }
            return
        }
        await MainActor.run {
            model.isLoading = true
        }
        // Read on its own, so the jiggler toggle shows the device's state even if the rest fails.
        async let jigglerRequest = try? client.getMouseJiggler()
        // On its own too: the KVM asks GL.iNet's server, which can be slow or out of reach.
        async let firmwareRequest: Void = checkFirmware(client: client)
        async let systemRequest: Void = loadSystemAndNetwork(client: client)
        do {
            async let keymapsRequest = client.getHidKeymaps()
            async let streamer = client.getStreamerState()
            let loadedConfig = try await client.getSystemConfig()
            let km = try await keymapsRequest
            let st = try await streamer
            let edidValue = try await client.getEDID()
            await MainActor.run {
                model.config = loadedConfig
                inputManager.applyConfiguredMouseMode(isAbsolute: loadedConfig.isAbsoluteMouse)
                inputManager.noteKVMShortcuts(loadedConfig.shortcuts, from: client)
                webRTCManager.setPreferLowLatencyPlayout(loadedConfig.videoProcessing == "low_latency_first")
                // A connect after this one is refused up front if the device is in WebRTC (Native)
                // mode, which Overlook cannot stream from.
                if let address = connection.connectedDevice?.address {
                    webRTCManager.noteVideoMode(loadedConfig.videoMode, for: address)
                }
                model.keymaps = km
                model.streamerState = st
                model.currentEdid = edidValue
                syncEdidSelectionFromCurrent()
                model.selectedVideoQualityPreset = Self.videoQualityPresetTag(forStreamQuality: loadedConfig.streamQuality)
                syncStreamerDraft(from: st)
                model.isLoading = false
            }
        } catch {
            await MainActor.run {
                model.isLoading = false
                recordError("Failed to load settings: \(error)")
            }
        }
        if let jiggler = await jigglerRequest {
            inputManager.applyDeviceJigglerState(jiggler)
        }
        await firmwareRequest
        await systemRequest
    }

    // MARK: - System and network

    /// The KVM's clock, timezones, hostname, Ethernet and Wi-Fi, each on its own: one the KVM
    /// doesn't answer leaves its row empty, not the panel.
    private func loadSystemAndNetwork(client: GLKVMClient) async {
        async let time = try? client.getSystemTime()
        async let zones = try? client.getTimezoneList()
        async let hostname = try? client.getHostname()
        async let network = Result { try await client.getNetworkConfig() }
        async let wifi = client.getWiFiStatus()
        let (t, z, h, n, w) = await (time, zones, hostname, network, wifi)
        model.systemTime = t
        model.timezones = z ?? []
        model.hostname = h
        switch n {
        case .success(let config):
            model.networkConfig = config
            model.networkConfigUnavailable = nil
        case .failure(let error):
            model.networkConfig = nil
            if case GLKVMClient.ClientError.httpError(_, let body?) = error, body.localizedCaseInsensitiveContains("not found") {
                model.networkConfigUnavailable = WebUISettingsPanelModel.ethernetNotInUse
            } else {
                model.networkConfigUnavailable = "Not reported"
            }
        }
        model.wifi = w
        model.resetWiFiSetup()
        if w != nil {
            await loadSavedWiFi(client: client)
        }
    }

    func setTimezone(_ name: String) async {
        guard let client = connection.glkvmClient, name != model.systemTime?.timezoneName else { return }
        do {
            try await client.setTimezone(name)
            model.systemTime = (try? await client.getSystemTime()) ?? GLKVMSystemTime(timezoneName: name, date: nil)
        } catch {
            recordError("Failed to set the timezone: \(error)")
        }
    }

    func setHostname(_ hostname: String) async {
        let trimmed = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let client = connection.glkvmClient, !trimmed.isEmpty, trimmed != model.hostname else { return }
        do {
            try await client.setHostname(trimmed)
            model.hostname = (try? await client.getHostname()) ?? trimmed
        } catch {
            recordError("Failed to set the hostname: \(error)")
        }
    }

    /// Sends new Ethernet settings. A static address other than the one this window is
    /// connected through moves the saved device there and reconnects to it; one the window
    /// isn't using (it's on Tailscale, say) is added to the device. Switching to DHCP can move
    /// the KVM anywhere: Search for KVM finds it.
    func applyNetworkConfig(_ config: GLKVMNetworkConfig) async {
        guard let client = connection.glkvmClient, config.isValidStatic else { return }
        let previousIP = model.networkConfig?.ipAddress
        let current = connection.connectedDevice?.address
        model.isApplyingNetwork = true
        defer { model.isApplyingNetwork = false }
        webRTCManager.log.notice(.device, "Changing the KVM's Ethernet to \(config.mode == .dhcp ? "DHCP" : "static \(config.ipAddress)")")
        do {
            try await client.setNetworkConfig(config)
        } catch GLKVMClient.ClientError.httpError(let status, let body) {
            recordError("The KVM refused the network settings (HTTP \(status)\(body.map { ": \($0)" } ?? "")).")
            return
        } catch {
            // No reply: the KVM may have moved before it answered.
            webRTCManager.log.warning(.device, "No reply to the network change (\(error)); it may have taken effect")
        }
        if config.mode == .staticIP, let current, config.ipAddress != previousIP {
            let moved = DeviceAddress(host: config.ipAddress, port: current.port)
            model.moveToAddress?(moved, current.host == previousIP)
            if current.host == previousIP { return }
        }
        try? await Task.sleep(for: .seconds(2))
        if let read = try? await client.getNetworkConfig() {
            model.networkConfig = read
        }
    }

    // MARK: - Wi-Fi

    /// How long a join waits before it first reads the KVM's Wi-Fi, how often it reads it again,
    /// and when it stops.
    struct WiFiJoinTiming {
        var settle: Duration
        var poll: Duration
        var limit: Duration

        static let standard = WiFiJoinTiming(settle: .seconds(3), poll: .seconds(3), limit: .seconds(45))
    }

    /// Whether this window reaches the KVM over its Wi-Fi: turning Wi-Fi off, or forgetting the
    /// joined network, asks first then.
    func wifiCarriesThisWindow() -> Bool {
        model.wifi?.carriesWindow(
            host: connection.connectedDevice?.address.host,
            ethernetInUse: !model.isEthernetUnused
        ) ?? false
    }

    func scanWiFi() async {
        guard let client = connection.glkvmClient, !model.isScanningWiFi else { return }
        model.isScanningWiFi = true
        defer { model.isScanningWiFi = false }
        do {
            model.wifiNetworks = try await client.scanWiFi()
            model.hasScannedWiFi = true
            model.wifiError = nil
        } catch {
            model.wifiError = "Couldn't scan for networks: \(Self.describeWiFiError(error))."
        }
    }

    func setWiFiEnabled(_ enabled: Bool) async {
        guard let client = connection.glkvmClient, !model.isChangingWiFi else { return }
        model.isChangingWiFi = true
        defer { model.isChangingWiFi = false }
        model.wifiError = nil
        webRTCManager.log.notice(.device, "Turning the KVM's Wi-Fi \(enabled ? "on" : "off")")
        do {
            try await client.setWiFiEnabled(enabled)
        } catch let error where !Self.isNoReply(error) {
            model.wifiError = "Couldn't turn Wi-Fi \(enabled ? "on" : "off"): \(Self.describeWiFiError(error))."
            return
        } catch {
            webRTCManager.log.warning(.device, "No reply to the Wi-Fi change (\(error)); it may have taken effect")
        }
        if !enabled {
            model.wifiNetworks = []
            model.hasScannedWiFi = false
        }
        try? await Task.sleep(for: wifiJoinTiming.settle)
        await reloadWiFi(client: client)
    }

    /// Joins `ssid`, then follows the KVM as an Ethernet change does: reads the address the new
    /// network gave it, moves the saved KVM there (reconnecting when the window was on the old
    /// one) or adds it, and offers Search for KVM when the window lost the KVM and can't tell.
    func joinWiFi(ssid: String, password: String) async {
        guard let client = connection.glkvmClient, !model.isChangingWiFi else { return }
        let current = connection.connectedDevice?.address
        let oldAddress = model.wifi?.connected == true ? model.wifi?.ipAddress : nil
        model.isChangingWiFi = true
        model.wifiProgress = "Joining \(ssid)…"
        model.wifiError = nil
        model.wifiLostOnJoin = nil
        defer {
            model.isChangingWiFi = false
            model.wifiProgress = nil
        }
        webRTCManager.log.notice(.device, "Joining the KVM to the Wi-Fi network \(ssid)")
        do {
            try await client.joinWiFi(ssid: ssid, password: password)
        } catch let error where !Self.isNoReply(error) {
            model.wifiError = "Couldn't join \(ssid): \(Self.describeWiFiError(error))."
            return
        } catch {
            // No reply: the KVM may have left the network this window reaches it on.
            webRTCManager.log.warning(.device, "No reply to the Wi-Fi join (\(error)); it may have taken effect")
        }
        let newAddress = await waitForJoin(ssid: ssid, client: client)
        switch WiFiJoinFollowUp.decide(windowHost: current?.host, oldAddress: oldAddress, newAddress: newAddress) {
        case .none:
            if newAddress == nil {
                model.wifiError = "The KVM didn't report joining \(ssid). Check the password, then try again."
            }
        case .addAddress(let host):
            if let current {
                model.moveToAddress?(DeviceAddress(host: host, port: current.port), false)
            }
        case .moveAndReconnect(let host):
            if let current {
                model.moveToAddress?(DeviceAddress(host: host, port: current.port), true)
            }
        case .offerSearch:
            webRTCManager.log.notice(.device, "Lost the KVM after it joined \(ssid); its new address is unknown")
            model.wifiLostOnJoin = ssid
        }
        await loadSavedWiFi(client: client)
    }

    func forgetWiFi(ssid: String) async {
        guard let client = connection.glkvmClient, !model.isChangingWiFi else { return }
        model.isChangingWiFi = true
        defer { model.isChangingWiFi = false }
        model.wifiError = nil
        webRTCManager.log.notice(.device, "Forgetting the KVM's Wi-Fi network \(ssid)")
        do {
            try await client.forgetWiFi(ssid: ssid)
        } catch {
            model.wifiError = "Couldn't forget \(ssid): \(Self.describeWiFiError(error))."
            return
        }
        await reloadWiFi(client: client)
    }

    /// Reads the KVM's Wi-Fi until it reports `ssid` joined with an address, or the time is up.
    private func waitForJoin(ssid: String, client: GLKVMClient) async -> String? {
        let deadline = ContinuousClock.now + wifiJoinTiming.limit
        try? await Task.sleep(for: wifiJoinTiming.settle)
        // A closed window cancels the wait; there is no one left to tell where the KVM went.
        while !Task.isCancelled {
            if let status = await client.getWiFiStatus() {
                model.wifi = status
                if status.connected, status.ssid == ssid, let address = status.ipAddress {
                    return address
                }
            }
            guard ContinuousClock.now < deadline else { return nil }
            try? await Task.sleep(for: wifiJoinTiming.poll)
        }
        return nil
    }

    /// The status and saved networks after a change. A status the KVM doesn't answer (the window
    /// lost it) keeps the last one rather than hiding the Wi-Fi rows.
    private func reloadWiFi(client: GLKVMClient) async {
        if let status = await client.getWiFiStatus() {
            model.wifi = status
        }
        await loadSavedWiFi(client: client)
    }

    private func loadSavedWiFi(client: GLKVMClient) async {
        do {
            model.savedWiFiNetworks = try await client.savedWiFiNetworks()
        } catch {
            model.savedWiFiNetworks = []
            model.wifiError = "Couldn't read the saved networks: \(Self.describeWiFiError(error))."
        }
    }

    /// A refusal or a reply that says it failed, as against no reply at all (the KVM may have
    /// moved before it answered).
    nonisolated static func isNoReply(_ error: Error) -> Bool {
        !(error is GLKVMClient.ClientError) && !(error is GLKVMClient.WiFiReplyError)
    }

    nonisolated static func describeWiFiError(_ error: Error) -> String {
        switch error {
        case GLKVMClient.WiFiReplyError.unreadable, GLKVMClient.ClientError.decodingFailed:
            return "the KVM's reply couldn't be read"
        case GLKVMClient.WiFiReplyError.failed:
            return "the KVM reported that it failed"
        case GLKVMClient.ClientError.httpError(let status, let body):
            return "the KVM refused (HTTP \(status)\(body.map { ": \($0)" } ?? ""))"
        case let urlError as URLError:
            return urlError.localizedDescription
        default:
            return String(describing: error)
        }
    }

    /// Reset to Factory Settings. The KVM restarts with its settings, network, password and certificate
    /// gone, so the window then disconnects and forgets the device's sign-in and pin.
    func resetKVM() async {
        guard let client = connection.glkvmClient else { return }
        model.isResettingKVM = true
        defer { model.isResettingKVM = false }
        webRTCManager.log.notice(.device, "Factory reset requested")
        do {
            try await client.resetToFactorySettings()
        } catch GLKVMClient.ClientError.httpError(let status, let body) {
            recordError("The KVM refused the reset (HTTP \(status)\(body.map { ": \($0)" } ?? "")).")
            return
        } catch {
            webRTCManager.log.warning(.device, "No reply to the reset (\(error)); it may be resetting")
        }
        model.kvmWasReset?()
    }

    // MARK: - Firmware

    /// Reads the KVM's firmware version and whether GL.iNet offers a newer one.
    func checkFirmware() async {
        guard let client = connection.glkvmClient else { return }
        await checkFirmware(client: client)
    }

    private func checkFirmware(client: GLKVMClient) async {
        // Check Again clears what the last update said; an update under way keeps its row.
        if !model.firmwareUpdate.isBusy {
            model.firmwareUpdate = .idle
        }
        await MainActor.run { model.isCheckingFirmware = true }
        let status = await client.firmwareStatus()
        await MainActor.run {
            connection.firmware = status
            model.isCheckingFirmware = false
        }
    }

    // MARK: - Firmware update

    /// How long the KVM's own upgrading page allows for the install and restart.
    nonisolated static let firmwareRestartTime: TimeInterval = 180
    /// How long after the install starts the update stops waiting for the KVM to answer again.
    nonisolated static let firmwareComeBackLimit: TimeInterval = 600
    /// How long the update waits for the session to sign in again before leaving it to the operator.
    nonisolated static let firmwareSignInLimit: TimeInterval = 90
    /// Download progress replies that may fail in a row before the update gives up.
    nonisolated static let firmwareProgressFailureLimit = 30

    /// The operator's Update: downloads the newest release on the KVM, installs it keeping the
    /// KVM's settings, waits for the KVM to restart and reconnects the session. Runs in the model,
    /// so closing the panel does not stop it.
    func updateFirmware() {
        guard !model.firmwareUpdate.isBusy,
              let client = connection.glkvmClient,
              let firmware = connection.firmware, firmware.isUpdateAvailable,
              let target = firmware.latest else { return }
        let actions = self
        model.firmwareUpdate = .downloading(fraction: nil)
        model.firmwareUpdateTask = Task { @MainActor in
            await actions.runFirmwareUpdate(client: client, target: target, installedBefore: firmware.installed)
            actions.model.firmwareUpdateTask = nil
        }
    }

    /// Stops the download; offered only while downloading, as the install cannot be stopped.
    func cancelFirmwareDownload() {
        guard case .downloading = model.firmwareUpdate else { return }
        model.firmwareUpdateTask?.cancel()
    }

    private func runFirmwareUpdate(client: GLKVMClient, target: String, installedBefore: String?) async {
        let log = webRTCManager.log
        log.notice(.device, "Firmware update to \(target) requested (installed: \(installedBefore ?? "unknown"))")

        // 1. The KVM downloads the release from GL.iNet.
        model.firmwareUpdate = .downloading(fraction: nil)
        do {
            try await downloadFirmware(client: client)
        } catch {
            try? await client.cancelFirmwareDownload()
            if Task.isCancelled {
                log.notice(.device, "Firmware download cancelled")
                model.firmwareUpdate = .idle
            } else {
                failFirmwareUpdate("The KVM could not download the update: \(Self.describe(error))", log: log)
            }
            return
        }
        guard !Task.isCancelled else {
            try? await client.cancelFirmwareDownload()
            model.firmwareUpdate = .idle
            return
        }

        // 2. The KVM checks the file and starts installing it.
        model.firmwareUpdate = .installing
        log.notice(.device, "Firmware downloaded; asking the KVM to install it, keeping its settings")
        do {
            let reply = try await client.installFirmware(keepingSettings: true)
            if reply.isSignatureRejected {
                try? await client.cancelFirmwareDownload()
                failFirmwareUpdate("The KVM refused the download: its signature is not valid. Nothing was installed.", log: log)
                return
            }
            guard reply.hasStarted else {
                failFirmwareUpdate("The KVM could not verify the download, so it did not install it.", log: log)
                return
            }
        } catch GLKVMClient.ClientError.httpError(let status, let body) {
            failFirmwareUpdate("The KVM did not start the update (HTTP \(status)\(body.map { ": \($0)" } ?? "")).", log: log)
            return
        } catch {
            // No reply at all: the KVM may have started restarting before it answered. Waiting
            // for it, then reading its version, tells whether it did.
            log.warning(.device, "No reply to the install request (\(Self.describe(error))); waiting for the KVM in case it started")
        }

        // 3. The KVM installs and restarts. It is back once it has stopped answering and
        // answers again, or answers after the time its own upgrading page allows.
        let startedAt = Date()
        model.firmwareUpdate = .restarting(startedAt: startedAt)
        log.notice(.device, "Firmware install started; waiting for the KVM to restart")
        var wentAway = false
        // Set when the session has signed in again meanwhile, through Search for KVM or Reconnect.
        var reconnectedMeanwhile = false
        while true {
            if let current = connection.glkvmClient, current !== client {
                reconnectedMeanwhile = true
                break
            }
            let elapsed = Date().timeIntervalSince(startedAt)
            if elapsed > Self.firmwareComeBackLimit {
                failFirmwareUpdate(
                    "The KVM has not answered for \(Int(Self.firmwareComeBackLimit / 60)) minutes since the update started. Check it, then use Reconnect.",
                    log: log
                )
                return
            }
            if await client.isAnswering() {
                if wentAway || elapsed >= Self.firmwareRestartTime { break }
            } else if !wentAway {
                wentAway = true
                log.notice(.device, "The KVM stopped answering after \(Int(elapsed)) s; it is restarting")
            }
            try? await Task.sleep(for: .seconds(2))
        }
        if reconnectedMeanwhile {
            log.notice(.device, "The session signed in again after \(Int(Date().timeIntervalSince(startedAt))) s; reading the KVM's version")
        } else {
            log.notice(.device, "The KVM answers again after \(Int(Date().timeIntervalSince(startedAt))) s; reconnecting")
        }

        // 4. A restarted kvmd has forgotten the session's token: the window's Reconnect signs in
        // again. Its version is read through whichever client the session then holds.
        model.firmwareUpdate = .reconnecting
        if !reconnectedMeanwhile {
            model.reconnectSession?()
        }
        let deadline = Date().addingTimeInterval(Self.firmwareSignInLimit)
        while Date() < deadline {
            try? await Task.sleep(for: .seconds(3))
            guard let current = connection.glkvmClient, let status = await current.firmwareStatus(),
                  status.installed != nil else { continue }
            connection.firmware = status
            finishFirmwareUpdate(installed: status.installed, target: target, installedBefore: installedBefore, log: log)
            return
        }
        model.firmwareUpdate = .finished("The KVM is back. Once the session has signed in again, Check Again shows its version.")
        log.notice(.device, "Firmware update: the KVM is back, but the session has not signed in again yet")
    }

    /// Starts the download and follows it to the end, as the web interface does: once a second,
    /// and again two seconds after a reply that failed.
    private func downloadFirmware(client: GLKVMClient) async throws {
        let started = try await client.startFirmwareDownload()
        var total = started.size
        var failures = 0
        while true {
            try Task.checkCancellation()
            try await Task.sleep(for: .seconds(1))
            let progress: GLKVMFirmwareDownload
            do {
                progress = try await client.firmwareDownloadProgress()
                failures = 0
            } catch {
                try Task.checkCancellation()
                failures += 1
                if failures >= Self.firmwareProgressFailureLimit { throw error }
                try await Task.sleep(for: .seconds(2))
                continue
            }
            if let reported = progress.totalSize, reported > 0 { total = reported }
            guard let total, total > 0, let size = progress.size else { continue }
            model.firmwareUpdate = .downloading(fraction: min(Double(size) / Double(total), 1))
            if size >= total { return }
        }
    }

    private func finishFirmwareUpdate(installed: String?, target: String, installedBefore: String?, log: SessionLog) {
        let installedVersion = installed.flatMap(FirmwareVersion.init)
        if let installed, installed == target || (installedVersion != nil && installedVersion == FirmwareVersion(target)) {
            model.firmwareUpdate = .finished("Updated to \(installed).")
            log.notice(.device, "Firmware updated to \(installed)")
        } else if let installed, installed == installedBefore {
            failFirmwareUpdate("The KVM restarted, but it still runs \(installed): the update did not install.", log: log)
        } else {
            let now = installed ?? "an unknown version"
            model.firmwareUpdate = .finished("The KVM now runs \(now).")
            log.notice(.device, "Firmware update finished; the KVM runs \(now) (expected \(target))")
        }
    }

    private func failFirmwareUpdate(_ message: String, log: SessionLog) {
        model.firmwareUpdate = .failed(message)
        log.error(.device, "Firmware update: \(message)")
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case GLKVMClient.ClientError.httpError(let status, let body):
            return "HTTP \(status)" + (body.map { ", \($0)" } ?? "")
        case let urlError as URLError:
            return urlError.localizedDescription
        default:
            return String(describing: error)
        }
    }

    // MARK: - Mouse jiggler

    /// Switches the device's mouse jiggler and shows what the device then reports.
    func setMouseJiggler(_ on: Bool) async {
        guard let client = connection.glkvmClient else { return }
        model.isApplyingJiggler = true
        do {
            try await client.setMouseJiggler(on)
            // The `hid` event on the HID socket reports the change too; reading it back here also
            // works while that socket is down.
            if let state = try await client.getMouseJiggler() {
                inputManager.applyDeviceJigglerState(state)
            }
            // The web UI stores its jiggler switch in `mouse_jiggle`. It moves nothing, but left
            // alone it would say the opposite of what the device is doing, so it is kept in step.
            // Writes merge, so this touches no other key.
            updateConfig { $0.mouseJiggle = on }
        } catch {
            recordError("Failed to switch the mouse jiggler: \(error)")
        }
        model.isApplyingJiggler = false
    }

    /// The jiggler toggle: on while the device reports the jiggler active.
    var mouseJigglerBinding: Binding<Bool> {
        Binding(
            get: { inputManager.deviceJiggler?.isActive ?? false },
            set: { on in
                Task { await setMouseJiggler(on) }
            }
        )
    }

    // MARK: - Errors

    func recordError(_ message: String) {
        model.errorMessage = message
        model.errorHistory.insert(WebUISettingsPanelModel.ErrorEntry(date: Date(), message: message), at: 0)
        if model.errorHistory.count > 50 {
            model.errorHistory.removeLast(model.errorHistory.count - 50)
        }
    }

    // MARK: - Keyboard

    func availableKeymaps() -> [String] {
        if let loadedKeymaps = model.keymaps {
            let list = loadedKeymaps.keymaps.available
            if let current = model.config?.keymap, !current.isEmpty, !list.contains(current) {
                return [current] + list
            }
            return list
        }
        if let current = model.config?.keymap, !current.isEmpty {
            return [current]
        }
        return ["en-us"]
    }

    // MARK: - Video quality presets

    /// The Quality picker entry for a stored `stream_quality`: the preset with that value, or
    /// Custom for any other value (Auto, 5, among them) and for none (missing, or not a number).
    nonisolated static func videoQualityPresetTag(forStreamQuality streamQuality: Int?) -> Int {
        streamQuality.flatMap { QualityPreset(rawValue: $0)?.rawValue } ?? WebUISettingsPanelModel.videoQualityCustomTag
    }

    /// Whether the device's current EDID, as last read from it, is a 4K catalog entry. False
    /// while the EDID is not loaded yet.
    var isCurrentEdid4K: Bool {
        QualityPreset.is4K(edidCatalogID: currentEdidCatalogID)
    }

    func applyVideoQualityPreset(_ tag: Int) async {
        guard tag != WebUISettingsPanelModel.videoQualityCustomTag else { return }
        guard let client = connection.glkvmClient else { return }
        guard let preset = QualityPreset(rawValue: tag) else { return }

        let params = QualityPreset.params(for: preset, is4K: isCurrentEdid4K)

        await MainActor.run {
            model.isApplyingStreamer = true
        }

        do {
            try await client.setStreamerParams(params)
            try? await Task.sleep(nanoseconds: 300_000_000)
            let st = try? await client.getStreamerState()
            await MainActor.run {
                model.streamerState = st
                syncStreamerDraft(from: st)
            }
        } catch {
            await MainActor.run {
                recordError("Failed to apply quality preset: \(error)")
            }
        }

        await MainActor.run {
            model.isApplyingStreamer = false
            updateConfig { $0.streamQuality = preset.streamQuality }
        }
    }

    // MARK: - EDID

    func normalizedEdid(_ value: String) -> String {
        value
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .lowercased()
    }

    /// The catalog id of the entry whose bytes are the device's current EDID (`currentEdid`, as
    /// last read from the device); nil when that is not loaded yet or matches no entry.
    var currentEdidCatalogID: String? {
        let normalizedCurrent = normalizedEdid(model.currentEdid)
        guard !normalizedCurrent.isEmpty else { return nil }
        return EDIDCatalog.options.first(where: { opt in
            guard let edid = EDIDCatalog.resolvedEdid(for: opt) else { return false }
            return normalizedEdid(edid) == normalizedCurrent
        })?.id
    }

    func syncEdidSelectionFromCurrent() {
        model.isProgrammaticEdidSelectionUpdate = true
        defer {
            Task { @MainActor in
                await Task.yield()
                model.isProgrammaticEdidSelectionUpdate = false
            }
        }

        let normalizedCurrent = normalizedEdid(model.currentEdid)
        if normalizedCurrent.isEmpty {
            model.fittedElsewhere = nil
            model.selectedEdidOption = EDIDCatalog.customOptionID
            model.customEdidDraft = ""
            return
        }

        if let matchID = currentEdidCatalogID {
            model.fittedElsewhere = nil
            model.selectedEdidOption = matchID
            model.customEdidDraft = model.currentEdid
            return
        }

        // One of Overlook's own: the entry it fits on this screen, or "Fitted for another
        // screen". Never Custom.
        if let fitted = FittedEDID(hex: model.currentEdid) {
            let selection = Self.fitSelection(
                for: fitted,
                fullScreen: fitThisMac?.fit(.fullScreen),
                maximized: fitThisMac?.fit(.maximized)
            )
            model.fittedElsewhere = selection == FitThisMacTarget.otherScreenOptionID ? fitted : nil
            model.selectedEdidOption = selection
            model.customEdidDraft = model.currentEdid
            return
        }

        model.fittedElsewhere = nil
        model.selectedEdidOption = EDIDCatalog.customOptionID
        model.customEdidDraft = model.currentEdid
    }

    /// The picker entry for one of Overlook's EDIDs: Full screen or Maximized window when it is
    /// that entry's size and refresh (Full screen first when both are), otherwise the disabled
    /// "Fitted for another screen" row.
    static func fitSelection(for fitted: FittedEDID, fullScreen: FitThisMac.Fit?, maximized: FitThisMac.Fit?) -> String {
        if let fullScreen, fitted.matches(fullScreen) { return FitThisMacTarget.fullScreen.optionID }
        if let maximized, fitted.matches(maximized) { return FitThisMacTarget.maximized.optionID }
        return FitThisMacTarget.otherScreenOptionID
    }

    /// Shows the right Fit this Mac entry again after the screen or the mode changed, when the
    /// device's EDID is one of Overlook's. Anything else is left alone, a Custom draft included.
    func resyncFitSelection() {
        guard FittedEDID(hex: model.currentEdid) != nil, !model.isApplyingEdid else { return }
        syncEdidSelectionFromCurrent()
    }

    /// What choosing an entry in the EDID menu does: a Fit this Mac entry generates and applies
    /// its EDID, a preset applies its blob, Custom opens the text box.
    func chooseEdidOption(_ id: String) {
        if let target = FitThisMacTarget(optionID: id) {
            // Kept per KVM on this Mac, for the refit offer (`RefitOffer`).
            if let device = connection.connectedDevice, device.isSaved {
                fitThisMac?.rememberEntry(target, forDeviceID: device.id)
            }
            model.selectedEdidOption = id
            Task { await applyFit(target) }
            return
        }
        if id == EDIDCatalog.customOptionID {
            model.selectedEdidOption = id
            return
        }
        guard let edid = EDIDCatalog.resolvedEdid(forID: id) else { return }
        model.selectedEdidOption = id
        Task { await applyEdid(edid) }
    }

    /// The hex Overlook sends for `fit`: the generator's, in the catalog's form.
    static func edidHex(for fit: FitThisMac.Fit) throws -> String {
        try EDIDGenerator.make(width: fit.width, height: fit.height, refreshHz: fit.refreshHz).hex
    }

    /// The refit offer's Refit for this Mac: the entry is shown as chosen and applied, as
    /// choosing it in the EDID menu does. True when the device took it.
    func refit(_ target: FitThisMacTarget) async -> Bool {
        model.selectedEdidOption = target.optionID
        return await applyFit(target)
    }

    /// Works out the entry's size for this screen and mode, generates its EDID, and applies it
    /// the way Custom does (`api/upgrade/edid`, then read back). True when the device took it.
    @discardableResult
    func applyFit(_ target: FitThisMacTarget) async -> Bool {
        fitThisMac?.recompute()
        guard let fit = fitThisMac?.fit(target) else {
            recordError("Fit this Mac: no \(target.label.lowercased()) size for this screen")
            syncEdidSelectionFromCurrent()
            return false
        }
        do {
            return await applyEdid(try Self.edidHex(for: fit))
        } catch {
            recordError("Fit this Mac: could not generate an EDID for \(fit.detail): \(error)")
            syncEdidSelectionFromCurrent()
            return false
        }
    }

    /// Sends `value` and reads the EDID back. True when both worked.
    @discardableResult
    func applyEdid(_ value: String) async -> Bool {
        guard let client = connection.glkvmClient else { return false }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        model.isApplyingEdid = true

        do {
            try await client.setEDID(trimmed)
            let updated = try await client.getEDID()
            model.currentEdid = updated
            syncEdidSelectionFromCurrent()
            model.isApplyingEdid = false
            return true
        } catch {
            model.isApplyingEdid = false
            recordError("Failed to apply EDID: \(error)")
            return false
        }
    }
}

/// Streamer parameter drafts, debounced apply, and commit-on-blur.
extension WebUISettingsActions {
    // MARK: - Streamer params

    func syncStreamerDraft(from state: GLKVMStreamerState?) {
        guard let params = state?.params else { return }

        if model.focusedStreamerField != nil { return }

        model.isProgrammaticStreamerDraftUpdate = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            model.isProgrammaticStreamerDraftUpdate = false
        }

        if let desiredFps = params.desiredFps { model.streamerDesiredFps = desiredFps }
        if let quality = params.quality { model.streamerQuality = quality }
        if let bitrate = params.h264Bitrate { model.streamerH264Bitrate = bitrate }
        if let gop = params.h264Gop { model.streamerH264Gop = gop }
        if let zeroDelay = params.zeroDelay { model.streamerZeroDelay = zeroDelay }
        if let resolution = params.resolution { model.streamerResolution = resolution }

        model.streamerDesiredFpsText = String(model.streamerDesiredFps)
        model.streamerQualityText = String(model.streamerQuality)
        model.streamerH264BitrateText = String(model.streamerH264Bitrate)
        model.streamerH264GopText = String(model.streamerH264Gop)
    }

    func scheduleStreamerApply() {
        guard model.isProgrammaticStreamerDraftUpdate == false else { return }
        model.applyStreamerTask?.cancel()
        model.applyStreamerTask = Task {
            // Debounced like `scheduleApply`, for the same reason.
            guard await Self.debounce(nanoseconds: 250_000_000) else { return }
            model.applyStreamerTask = nil
            await applyStreamerParams()
        }
    }

    func applyStreamerParams() async {
        guard let client = connection.glkvmClient else { return }
        guard model.streamerState != nil else { return }

        guard model.isProgrammaticStreamerDraftUpdate == false else { return }

        model.isApplyingStreamer = true

        let features = streamerFeatures

        let desiredFpsMin = streamerLimits?.desiredFps?.min ?? 1
        let desiredFpsMax = streamerLimits?.desiredFps?.max ?? 60
        let bitrateMin = streamerLimits?.h264Bitrate?.min ?? 100
        let bitrateMax = streamerLimits?.h264Bitrate?.max ?? 20000
        let gopMin = streamerLimits?.h264Gop?.min ?? 1
        let gopMax = streamerLimits?.h264Gop?.max ?? 300

        let clampedFps = clamp(model.streamerDesiredFps, min: desiredFpsMin, max: desiredFpsMax)
        let clampedQuality = clamp(model.streamerQuality, min: 0, max: 100)
        let clampedBitrate = clamp(model.streamerH264Bitrate, min: bitrateMin, max: bitrateMax)
        let clampedGop = clamp(model.streamerH264Gop, min: gopMin, max: gopMax)

        var params: [String: String] = [:]
        params["desired_fps"] = String(clampedFps)

        if features?.quality != false {
            params["quality"] = String(clampedQuality)
        }

        if features?.h264 != false {
            params["h264_bitrate"] = String(clampedBitrate)
            params["h264_gop"] = String(clampedGop)
        }

        if features?.zeroDelay != false {
            params["zero_delay"] = model.streamerZeroDelay ? "true" : "false"
        }

        if features?.resolution != false {
            let trimmed = model.streamerResolution.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                params["resolution"] = trimmed
            }
        }

        do {
            try await client.setStreamerParams(params)
            try? await Task.sleep(nanoseconds: 300_000_000)
            let st = try? await client.getStreamerState()
            model.streamerState = st
            syncStreamerDraft(from: st)
            model.isApplyingStreamer = false
        } catch {
            model.isApplyingStreamer = false
            recordError("Failed to apply streamer params: \(error)")
        }
    }

    func commitStreamerEditsAndApplyIfNeeded() {
        guard model.isProgrammaticStreamerDraftUpdate == false else { return }

        model.isProgrammaticStreamerDraftUpdate = true
        defer {
            Task { @MainActor in
                await Task.yield()
                model.isProgrammaticStreamerDraftUpdate = false
            }
        }

        let desiredFpsMin = streamerLimits?.desiredFps?.min ?? 1
        let desiredFpsMax = streamerLimits?.desiredFps?.max ?? 60
        let bitrateMin = streamerLimits?.h264Bitrate?.min ?? 100
        let bitrateMax = streamerLimits?.h264Bitrate?.max ?? 20000
        let gopMin = streamerLimits?.h264Gop?.min ?? 1
        let gopMax = streamerLimits?.h264Gop?.max ?? 300

        let parsedFps = Int(model.streamerDesiredFpsText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? model.streamerDesiredFps
        let parsedQuality = Int(model.streamerQualityText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? model.streamerQuality
        let parsedBitrate = Int(model.streamerH264BitrateText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? model.streamerH264Bitrate
        let parsedGop = Int(model.streamerH264GopText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? model.streamerH264Gop

        let nextFps = clamp(parsedFps, min: desiredFpsMin, max: desiredFpsMax)
        let nextQuality = clamp(parsedQuality, min: 0, max: 100)
        let nextBitrate = clamp(parsedBitrate, min: bitrateMin, max: bitrateMax)
        let nextGop = clamp(parsedGop, min: gopMin, max: gopMax)

        if nextFps != model.streamerDesiredFps { model.streamerDesiredFps = nextFps }
        if nextQuality != model.streamerQuality { model.streamerQuality = nextQuality }
        if nextBitrate != model.streamerH264Bitrate { model.streamerH264Bitrate = nextBitrate }
        if nextGop != model.streamerH264Gop { model.streamerH264Gop = nextGop }

        model.streamerDesiredFpsText = String(model.streamerDesiredFps)
        model.streamerQualityText = String(model.streamerQuality)
        model.streamerH264BitrateText = String(model.streamerH264Bitrate)
        model.streamerH264GopText = String(model.streamerH264Gop)

        // Apply once after commit.
        Task { @MainActor in
            await Task.yield()
            scheduleStreamerApply()
        }
    }

    var streamerResolutionSelection: Binding<String> {
        Binding(
            get: {
                let trimmed = model.streamerResolution.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { return "" }
                if Self.streamerResolutionPresets.contains(trimmed) {
                    return trimmed
                }
                return "custom"
            },
            set: { newValue in
                if newValue == "custom" {
                    return
                }
                model.streamerResolution = newValue
                scheduleStreamerApply()
            }
        )
    }

    func setPreferLowLatencyPlayout(_ prefer: Bool) {
        webRTCManager.setPreferLowLatencyPlayout(prefer)
    }

    // MARK: - Misc actions

    func clamp(_ value: Int, min: Int, max: Int) -> Int {
        if value < min { return min }
        if value > max { return max }
        return value
    }

    /// Reset Input and Video: restarts the KVM's keyboard and mouse (HID) and its video
    /// streamer, nothing else. Not a factory reset (`resetKVM`).
    func resetInputAndVideo() async {
        guard let client = connection.glkvmClient else { return }
        do {
            try await client.resetHid()
            try await client.resetStreamer()
        } catch {
            await MainActor.run {
                recordError("Failed to reset input and video: \(error)")
            }
        }
    }

}

/// `GLKVMSystemConfig` plumbing: debounced writes and the bindings the section views drive.
extension WebUISettingsActions {
    // MARK: - Config plumbing

    /// Changes the shown config and queues the keys that changed for the next write. Only those
    /// keys are written, over the config as the device holds it (`updateSystemConfig`).
    func updateConfig(_ mutate: (inout GLKVMSystemConfig) -> Void) {
        guard var next = model.config else { return }
        let previous = next
        mutate(&next)
        model.config = next
        let changes = next.changes(from: previous)
        guard !changes.isEmpty else { return }
        // Changes made within one debounce window go out together in one write.
        model.pendingConfigChanges.merge(changes) { _, newer in newer }
        scheduleApply()
    }

    func scheduleApply() {
        model.applyTask?.cancel()
        model.applyTask = Task {
            guard await Self.debounce(nanoseconds: 150_000_000) else { return }
            // From here the write is under way. Let go of the handle so a change made while it is
            // on its way only cancels its own wait: cancelling this task now would cancel the
            // request half-sent.
            model.applyTask = nil
            await applyPendingConfigChanges()
        }
    }

    /// Waits out a debounce window. Returns false when a newer change cancelled the wait, in which
    /// case the caller writes nothing and the newer change writes instead.
    ///
    /// This used to be `try? await Task.sleep`, which swallowed the cancellation: a cancelled
    /// sleep returns at once, so every superseded change went straight on to write, one write per
    /// stepper click or slider tick. The second check covers a cancel that comes after the sleep
    /// has finished but before this task runs again on the main actor.
    static func debounce(nanoseconds: UInt64) async -> Bool {
        do {
            try await Task.sleep(nanoseconds: nanoseconds)
        } catch {
            return false
        }
        return !Task.isCancelled
    }

    /// Writes the changes queued since the last write.
    func applyPendingConfigChanges() async {
        let changes = model.pendingConfigChanges
        model.pendingConfigChanges = [:]
        guard !changes.isEmpty else { return }
        await apply(changes)
    }

    func apply(_ changes: GLKVMJSONObject) async {
        guard let client = connection.glkvmClient else { return }
        model.configWritesInFlight += 1
        model.isApplying = true
        do {
            let updated = try await client.updateSystemConfig(changes)
            // The config only records the WebUI's preference; the device's HID gadget is switched
            // through hid/set_params, and it reports the result in a `hid` event. Without this the
            // toggle changed which reports Overlook sent, not which ones the device accepted.
            if changes[GLKVMSystemConfig.CodingKeys.isAbsoluteMouse.rawValue] != nil {
                try await client.setHIDParams(["mouse_output": updated.isAbsoluteMouse ? "usb" : "usb_rel"])
            }
            model.configWritesInFlight -= 1
            model.isApplying = model.configWritesInFlight > 0
            // While another write is on its way, or a change waits for one, this write's result
            // is not the latest; showing it would undo that change on screen until it lands.
            if model.configWritesInFlight == 0, model.pendingConfigChanges.isEmpty {
                model.config = updated
            }
            inputManager.setGLKVMAbsoluteMouseMode(updated.isAbsoluteMouse)
        } catch {
            model.configWritesInFlight -= 1
            model.isApplying = model.configWritesInFlight > 0
            recordError("Failed to apply settings: \(error)")
        }
    }

    // MARK: - Config bindings

    func bindingString(
        get: @escaping (GLKVMSystemConfig) -> String,
        set: @escaping (inout GLKVMSystemConfig, String) -> Void,
        defaultValue: String
    ) -> Binding<String> {
        Binding(
            get: { model.config.map(get) ?? defaultValue },
            set: { newValue in
                guard model.config != nil, !model.isLoading, !model.isApplying else { return }
                updateConfig { set(&$0, newValue) }
            }
        )
    }

    func bindingInt(
        get: @escaping (GLKVMSystemConfig) -> Int,
        set: @escaping (inout GLKVMSystemConfig, Int) -> Void,
        defaultValue: Int
    ) -> Binding<Int> {
        Binding(
            get: { model.config.map(get) ?? defaultValue },
            set: { newValue in
                guard model.config != nil, !model.isLoading, !model.isApplying else { return }
                updateConfig { set(&$0, newValue) }
            }
        )
    }

    func bindingBool(
        get: @escaping (GLKVMSystemConfig) -> Bool,
        set: @escaping (inout GLKVMSystemConfig, Bool) -> Void,
        defaultValue: Bool
    ) -> Binding<Bool> {
        Binding(
            get: { model.config.map(get) ?? defaultValue },
            set: { newValue in
                guard model.config != nil, !model.isLoading, !model.isApplying else { return }
                updateConfig { set(&$0, newValue) }
            }
        )
    }

    func bindingIntValue(get: @escaping (GLKVMSystemConfig) -> Int, defaultValue: Int) -> Int {
        model.config.map(get) ?? defaultValue
    }
}
