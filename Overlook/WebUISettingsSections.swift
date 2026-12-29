// swiftlint:disable file_length line_length
import SwiftUI
import AppKit

// Ticket 05: one struct per `DisclosureGroup` section of the settings panel.
//
// The panel body used to be a single ~450-line expression, so any change anywhere in it (a keystroke
// in a streamer field, a device list refresh, an expansion toggle) re-evaluated every picker in
// every section. Each section is its own view now, taking only what it needs: the expansion
// binding, the shared `WebUISettingsActions` (behaviour), the panel model when it renders model
// state, and an `@EnvironmentObject` only for the managers whose published state it actually reads.
//
// All option tables and formatters are `static let` so instantiating a section allocates nothing
// beyond the struct itself.

// MARK: - Video

struct VideoSettingsSection: View {
    @EnvironmentObject var connection: SessionConnection
    @EnvironmentObject var fitThisMac: FitThisMacModel
    @ObservedObject var model: WebUISettingsPanelModel

    @Binding var isExpanded: Bool
    let actions: WebUISettingsActions

    private static let processingOptions: [(String, String)] = [
        ("low_latency_first", "Low latency"),
        ("quality_first", "Smart"),
    ]

    var body: some View {
        DisclosureGroup(WebUISettingsPanel.PanelSection.video.title, isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                let modeBinding = actions.bindingString(
                    get: { $0.videoProcessing },
                    set: { $0.videoProcessing = $1 },
                    defaultValue: "low_latency_first"
                )
                Picker("Mode", selection: modeBinding) {
                    ForEach(Self.processingOptions, id: \.0) { value, label in
                        Text(label).tag(value)
                    }
                }
                .onChange(of: modeBinding.wrappedValue) { _, newValue in
                    actions.setPreferLowLatencyPlayout(newValue == "low_latency_first")
                }

                Picker("Quality", selection: $model.selectedVideoQualityPreset) {
                    ForEach(QualityPreset.allCases, id: \.rawValue) { preset in
                        Text(preset.label).tag(preset.rawValue)
                    }
                    Text("Custom").tag(WebUISettingsPanelModel.videoQualityCustomTag)
                }
                .disabled(connection.glkvmClient == nil || model.isLoading || model.isApplying || model.isApplyingStreamer || model.isApplyingEdid)
                .onChange(of: model.selectedVideoQualityPreset) { _, newValue in
                    guard model.isLoading == false else { return }
                    Task { await actions.applyVideoQualityPreset(newValue) }
                }

                LabeledContent("EDID") {
                    EDIDPopUpButton(
                        rows: EDIDPicker.rows(
                            fullScreen: fitThisMac.fit(.fullScreen),
                            maximized: fitThisMac.fit(.maximized),
                            fittedElsewhere: model.fittedElsewhere
                        ),
                        selectedID: model.selectedEdidOption,
                        onSelect: { id in actions.chooseEdidOption(id) }
                    )
                    .frame(maxWidth: .infinity)
                    // The pop-up's own height, not whatever the section has to spare.
                    .fixedSize(horizontal: false, vertical: true)
                }
                .disabled(connection.glkvmClient == nil || model.isLoading || model.isApplyingEdid)

                FitThisMacControls(mode: $fitThisMac.mode)

                if model.selectedEdidOption == EDIDCatalog.customOptionID {
                    TextEditor(text: $model.customEdidDraft)
                        .font(.body)
                        .frame(minHeight: 90, maxHeight: 160)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                        .disabled(connection.glkvmClient == nil || model.isApplyingEdid)

                    HStack {
                        Button("Apply custom EDID") {
                            Task { await actions.applyEdid(model.customEdidDraft) }
                        }
                        .disabled(
                            connection.glkvmClient == nil ||
                                model.isApplyingEdid ||
                                model.customEdidDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )

                        Spacer()
                    }
                }

                Picker("Orientation", selection: actions.bindingInt(
                    get: { $0.orientation },
                    set: { $0.orientation = $1 },
                    defaultValue: 0
                )) {
                    Text("0°").tag(0)
                    Text("90°").tag(90)
                    Text("180°").tag(180)
                    Text("270°").tag(270)
                }

                Toggle("Show Cursor", isOn: actions.bindingBool(
                    get: { $0.showCursor },
                    set: { $0.showCursor = $1 },
                    defaultValue: true
                ))

                if model.selectedVideoQualityPreset == WebUISettingsPanelModel.videoQualityCustomTag {
                    StreamerParamsSection(model: model, actions: actions)
                }
            }
            .padding(.top, 6)
        }
    }
}

// MARK: - Streamer params (nested inside Video)

/// The custom-quality streamer controls. Split out from `VideoSettingsSection` because it owns the
/// `@FocusState` for the numeric text fields; that focus is mirrored into the panel model so the
/// apply/sync logic can keep skipping updates while the user is typing.
struct StreamerParamsSection: View {
    @ObservedObject var model: WebUISettingsPanelModel
    let actions: WebUISettingsActions

    @FocusState private var focusedStreamerField: WebUISettingsPanelModel.StreamerField?

    private var streamerFeatures: GLKVMStreamerState.Features? { actions.streamerFeatures }
    private var streamerLimits: GLKVMStreamerState.Limits? { actions.streamerLimits }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Streamer")
                .font(.subheadline)

            HStack {
                Text("FPS")
                Spacer()
                TextField("", text: $model.streamerDesiredFpsText)
                    .frame(width: 70)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedStreamerField, equals: .fps)
                    .onSubmit {
                        focusedStreamerField = nil
                    }
                Stepper(
                    "",
                    value: $model.streamerDesiredFps,
                    in: (streamerLimits?.desiredFps?.min ?? 1)...(streamerLimits?.desiredFps?.max ?? 60)
                )
                .labelsHidden()
                .disabled(focusedStreamerField == .fps)
            }
            .disabled(model.streamerState == nil)
            .onChange(of: model.streamerDesiredFps) { _, _ in
                guard model.isProgrammaticStreamerDraftUpdate == false else { return }
                model.streamerDesiredFpsText = String(model.streamerDesiredFps)
                actions.scheduleStreamerApply()
            }

            HStack {
                Text("Quality")
                Spacer()
                TextField("", text: $model.streamerQualityText)
                    .frame(width: 70)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedStreamerField, equals: .quality)
                    .onSubmit {
                        focusedStreamerField = nil
                    }
                Stepper("", value: $model.streamerQuality, in: 0...100)
                    .labelsHidden()
                    .disabled(focusedStreamerField == .quality)
            }
            .disabled(model.streamerState == nil || streamerFeatures?.quality == false)
            .onChange(of: model.streamerQuality) { _, _ in
                guard model.isProgrammaticStreamerDraftUpdate == false else { return }
                model.streamerQualityText = String(model.streamerQuality)
                actions.scheduleStreamerApply()
            }

            HStack {
                Text("Bitrate")
                Spacer()
                TextField("", text: $model.streamerH264BitrateText)
                    .frame(width: 90)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedStreamerField, equals: .bitrate)
                    .onSubmit {
                        focusedStreamerField = nil
                    }
                Stepper(
                    "",
                    value: $model.streamerH264Bitrate,
                    in: (streamerLimits?.h264Bitrate?.min ?? 100)...(streamerLimits?.h264Bitrate?.max ?? 20000)
                )
                .labelsHidden()
                .disabled(focusedStreamerField == .bitrate)
            }
            .disabled(model.streamerState == nil || streamerFeatures?.h264 == false)
            .onChange(of: model.streamerH264Bitrate) { _, _ in
                guard model.isProgrammaticStreamerDraftUpdate == false else { return }
                model.streamerH264BitrateText = String(model.streamerH264Bitrate)
                actions.scheduleStreamerApply()
            }

            HStack {
                Text("GOP")
                Spacer()
                TextField("", text: $model.streamerH264GopText)
                    .frame(width: 70)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedStreamerField, equals: .gop)
                    .onSubmit {
                        focusedStreamerField = nil
                    }
                Stepper(
                    "",
                    value: $model.streamerH264Gop,
                    in: (streamerLimits?.h264Gop?.min ?? 1)...(streamerLimits?.h264Gop?.max ?? 300)
                )
                .labelsHidden()
                .disabled(focusedStreamerField == .gop)
            }
            .disabled(model.streamerState == nil || streamerFeatures?.h264 == false)
            .onChange(of: model.streamerH264Gop) { _, _ in
                guard model.isProgrammaticStreamerDraftUpdate == false else { return }
                model.streamerH264GopText = String(model.streamerH264Gop)
                actions.scheduleStreamerApply()
            }

            Toggle("Zero delay", isOn: $model.streamerZeroDelay)
                .disabled(model.streamerState == nil || streamerFeatures?.zeroDelay == false)
                .onChange(of: model.streamerZeroDelay) { _, _ in
                    guard model.isProgrammaticStreamerDraftUpdate == false else { return }
                    actions.scheduleStreamerApply()
                }

            Picker("Resolution", selection: actions.streamerResolutionSelection) {
                Text("Auto").tag("")
                Text("1920x1080").tag("1920x1080")
                Text("1600x900").tag("1600x900")
                Text("1280x720").tag("1280x720")
                Text("1024x768").tag("1024x768")
                Text("Custom").tag("custom")
            }
            .disabled(model.streamerState == nil || streamerFeatures?.resolution == false)

            if actions.streamerResolutionSelection.wrappedValue == "custom" {
                TextField("Custom resolution (e.g. 1920x1080)", text: $model.streamerResolution)
                    .textFieldStyle(.roundedBorder)
                    .disabled(model.streamerState == nil || streamerFeatures?.resolution == false)
                    .onChange(of: model.streamerResolution) { _, _ in
                        guard model.isProgrammaticStreamerDraftUpdate == false else { return }
                        guard focusedStreamerField == nil else { return }
                        actions.scheduleStreamerApply()
                    }
                    .focused($focusedStreamerField, equals: .resolution)
                    .onSubmit {
                        focusedStreamerField = nil
                    }
            }
        }
        .onChange(of: focusedStreamerField) { old, new in
            actions.setFocusedStreamerField(new)
            if old != nil, new == nil {
                actions.commitStreamerEditsAndApplyIfNeeded()
            }
        }
        // The mirror lives on the model, which outlives this view (ticket 03), so clear it on the
        // way out: `@FocusState` resets itself on unmount, and a stale non-nil mirror would make
        // `syncStreamerDraft` skip a later load.
        .onDisappear {
            actions.setFocusedStreamerField(nil)
        }
    }
}

// MARK: - Remote device

struct RemoteSettingsSection: View {
    @ObservedObject var model: WebUISettingsPanelModel

    @Binding var isExpanded: Bool
    let actions: WebUISettingsActions

    private static let integerFormatter: NumberFormatter = {
        let nf = NumberFormatter()
        nf.numberStyle = .none
        nf.generatesDecimalNumbers = false
        return nf
    }()

    private static let reverseScrollingOptions: [(String, String)] = [
        ("STANDARD", "Standard"),
        ("VERTICAL", "Vertical"),
        ("HORIZONTAL", "Horizontal"),
        ("BOTH", "Both"),
    ]

    var body: some View {
        DisclosureGroup(WebUISettingsPanel.PanelSection.remote.title, isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Mouse Control", isOn: actions.bindingBool(
                    get: { $0.mouseControl },
                    set: { $0.mouseControl = $1 },
                    defaultValue: true
                ))

                Toggle("Keyboard Control", isOn: actions.bindingBool(
                    get: { $0.keyboardControl },
                    set: { $0.keyboardControl = $1 },
                    defaultValue: true
                ))

                HStack {
                    Text("Mouse Polling")
                    Spacer()
                    let polling = actions.bindingInt(
                        get: { $0.mousePolling },
                        set: { $0.mousePolling = $1 },
                        defaultValue: 10
                    )
                    TextField("", value: polling, formatter: Self.integerFormatter)
                        .frame(width: 70)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                    Stepper("", value: polling, in: 1...60)
                        .labelsHidden()
                }

                HStack {
                    Text("Sensitivity")
                    Spacer()
                    let sensitivity = actions.bindingInt(
                        get: { $0.relativeSense },
                        set: { $0.relativeSense = $1 },
                        defaultValue: 10
                    )
                    TextField("", value: sensitivity, formatter: Self.integerFormatter)
                        .frame(width: 70)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                    Stepper("", value: sensitivity, in: 1...60)
                        .labelsHidden()
                }

                HStack {
                    Text("Scroll rate")
                    Spacer()
                    let scrollRate = actions.bindingInt(
                        get: { $0.scrollRate },
                        set: { $0.scrollRate = $1 },
                        defaultValue: 5
                    )
                    TextField("", value: scrollRate, formatter: Self.integerFormatter)
                        .frame(width: 70)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                    Stepper("", value: scrollRate, in: 1...30)
                        .labelsHidden()
                }

                Picker("Scroll direction", selection: actions.bindingString(
                    get: { $0.reverseScrolling },
                    set: { $0.reverseScrolling = $1 },
                    defaultValue: "STANDARD"
                )) {
                    ForEach(Self.reverseScrollingOptions, id: \.0) { value, label in
                        Text(label).tag(value)
                    }
                }

                MouseJigglerToggle(model: model, actions: actions)

                Picker("Mouse mode", selection: actions.bindingBool(
                    get: { $0.isAbsoluteMouse },
                    set: { $0.isAbsoluteMouse = $1 },
                    defaultValue: true
                )) {
                    Text("Relative").tag(false)
                    Text("Absolute").tag(true)
                }

                Stepper(
                    "Fingerbot strength: \(actions.bindingIntValue(get: { $0.fingerbotStrength }, defaultValue: 0))",
                    value: actions.bindingInt(
                        get: { $0.fingerbotStrength },
                        set: { $0.fingerbotStrength = $1 },
                        defaultValue: 0
                    ),
                    in: 0...100
                )
            }
            .padding(.top, 6)
        }
    }
}

// MARK: - Mouse jiggler

/// The device's mouse jiggler. It shows what the device reports rather than the config's
/// `mouse_jiggle`, which only records the web UI's switch: kvmd starts and stops the jiggler on
/// `hid/set_params` alone. Its own view, so a change on
/// `InputManager` re-evaluates this row and not the whole section.
struct MouseJigglerToggle: View {
    @EnvironmentObject var inputManager: InputManager
    @ObservedObject var model: WebUISettingsPanelModel
    let actions: WebUISettingsActions

    var body: some View {
        let jiggler = inputManager.deviceJiggler
        Toggle("Mouse Jiggle", isOn: actions.mouseJigglerBinding)
            // Off until the device has reported, and for a device without a jiggler.
            .disabled(jiggler?.isAvailable != true || model.isApplyingJiggler)
            .help(jiggler.map { state in
                state.isAvailable
                    ? "Moves the target's mouse slightly after \(state.interval.map { "\($0) s" } ?? "a while") without input, so it does not sleep or lock."
                    : "This device has no mouse jiggler."
            } ?? "Waiting for the device to report its mouse jiggler.")
    }
}

// MARK: - Keyboard

struct KeyboardSettingsSection: View {
    @ObservedObject var model: WebUISettingsPanelModel

    @Binding var isExpanded: Bool
    let actions: WebUISettingsActions

    var body: some View {
        DisclosureGroup(WebUISettingsPanel.PanelSection.keyboard.title, isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Keymap", selection: actions.bindingString(
                    get: { $0.keymap },
                    set: { $0.keymap = $1 },
                    defaultValue: "en-us"
                )) {
                    ForEach(actions.availableKeymaps(), id: \.self) { keymap in
                        Text(keymap).tag(keymap)
                    }
                }

                if let shortcuts = model.config?.shortcuts.filter({ !$0.keys.isEmpty }), !shortcuts.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Shortcuts")
                            .font(.subheadline)
                        Text(KVMShortcutText.panelHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        // The KVM's own list, from its web page (Toolbox › Shortcut). Each row
                        // sends its keys, as Keyboard › <KVM>'s Shortcuts does.
                        ForEach(shortcuts, id: \.self) { shortcut in
                            KVMShortcutRow(shortcut: shortcut, input: actions.inputManager)
                        }
                    }
                }
            }
            .padding(.top, 6)
        }
    }
}

// MARK: - System

/// The device's own system settings. App appearance is this Mac's, in Settings › General.
struct SystemSettingsSection: View {
    @ObservedObject var model: WebUISettingsPanelModel
    @Binding var isExpanded: Bool
    let actions: WebUISettingsActions

    private static let themeOptions: [(String, String)] = [
        ("0", "Light"),
        ("1", "Dark"),
    ]

    private static let section = WebUISettingsPanel.PanelSection.system

    var body: some View {
        DisclosureGroup(Self.section.title, isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                Picker(Self.section.rows[0], selection: actions.bindingString(
                    get: { $0.themeMode },
                    set: { $0.themeMode = $1 },
                    defaultValue: "0"
                )) {
                    ForEach(Self.themeOptions, id: \.0) { value, label in
                        Text(label).tag(value)
                    }
                }

                FirmwareRow(model: model, actions: actions, title: Self.section.rows[1])

                TimezoneRow(model: model, actions: actions, title: Self.section.rows[2])
            }
            .padding(.top, 6)
        }
    }
}

/// The KVM's firmware version and, when GL.iNet offers a newer release, that version, its release
/// notes and an Update button that installs it.
struct FirmwareRow: View {
    @ObservedObject var model: WebUISettingsPanelModel
    @EnvironmentObject private var connection: SessionConnection
    let actions: WebUISettingsActions
    let title: String

    @State private var showsReleaseNotes = false
    @State private var confirmsUpdate = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                Spacer()
                Text(connection.firmware?.installed ?? (model.isCheckingFirmware ? "Checking…" : "Unknown"))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if model.firmwareUpdate.isBusy {
                FirmwareUpdateProgress(
                    phase: model.firmwareUpdate,
                    target: connection.firmware?.latest,
                    onCancel: { actions.cancelFirmwareDownload() },
                    searchChoices: model.searchChoices,
                    onSearch: model.searchForKVM
                )
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    statusLabel
                    Spacer()
                    if model.isCheckingFirmware {
                        ProgressView().controlSize(.small)
                    } else if connection.firmware?.isUpdateAvailable == true {
                        Button("Update…") { confirmsUpdate = true }
                            .controlSize(.small)
                    } else {
                        Button("Check Again") {
                            Task { await actions.checkFirmware() }
                        }
                        .controlSize(.small)
                    }
                }
                .font(.callout)

                outcome
            }

            if let firmware = connection.firmware, firmware.isUpdateAvailable, let notes = firmware.releaseNotes {
                DisclosureGroup("Release Notes", isExpanded: $showsReleaseNotes) {
                    ScrollView {
                        Text(notes)
                            .font(.caption)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                }
                .font(.callout)
            }
        }
        .alert(updateTitle, isPresented: $confirmsUpdate) {
            Button("Update") { actions.updateFirmware() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The KVM downloads the update, installs it and restarts, which takes about 3 minutes. The video, keyboard and mouse stop until it is back, and then this window reconnects. The KVM keeps its settings. Don't unplug or power off the KVM while it updates.")
        }
    }

    private var updateTitle: String {
        if let latest = connection.firmware?.latest {
            return "Update the KVM to \(latest)?"
        }
        return "Update the KVM's firmware?"
    }

    @ViewBuilder
    private var statusLabel: some View {
        if let firmware = connection.firmware {
            if firmware.isUpdateAvailable, let latest = firmware.latest {
                Label("Update available: \(latest)", systemImage: "arrow.down.circle.fill")
                    .foregroundStyle(.orange)
            } else if firmware.latest != nil {
                Label("Up to date", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            } else {
                Label("Couldn't check for updates", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
                    .help("The KVM could not reach GL.iNet's update server.")
            }
        } else if !model.isCheckingFirmware {
            Label("Couldn't read the firmware version", systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    /// What the last update said, until the next check.
    @ViewBuilder
    private var outcome: some View {
        switch model.firmwareUpdate {
        case .finished(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        default:
            EmptyView()
        }
    }
}

/// The gear that opens the KVM panel, with an orange dot while the KVM's firmware has an update
/// on offer. The dot stays until the KVM runs that version.
struct KVMPanelGearIcon: View {
    @EnvironmentObject private var connection: SessionConnection

    var body: some View {
        Image(systemName: "gearshape")
            .consoleControlIcon()
            .overlay(alignment: .topTrailing) {
                if connection.firmware?.isUpdateAvailable == true {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 7, height: 7)
                        .offset(x: 2, y: -1)
                        .accessibilityLabel("Firmware update available")
                }
            }
    }
}

/// An update under way: the download's progress with Cancel, then the install and restart against
/// the time the KVM's own upgrading page allows, then the reconnect.
struct FirmwareUpdateProgress: View {
    let phase: FirmwareUpdatePhase
    let target: String?
    let onCancel: () -> Void
    /// Search for KVM, offered once the KVM has been gone longer than its upgrading page allows.
    var searchChoices: (() -> KVMDeviceManager.MovedDeviceSearchChoices?)? = nil
    var onSearch: ((KVMDeviceManager.MovedDeviceSearchOptions) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch phase {
            case .downloading(let fraction):
                HStack(spacing: 8) {
                    if let fraction {
                        ProgressView(value: fraction)
                        Text("\(Int((fraction * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Button("Cancel", action: onCancel)
                        .controlSize(.small)
                }
                caption("Downloading \(target ?? "the update")…")
            case .installing:
                ProgressView().progressViewStyle(.linear)
                caption("Checking and installing the update…")
            case .restarting(let startedAt):
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    let elapsed = context.date.timeIntervalSince(startedAt)
                    let allowed = WebUISettingsActions.firmwareRestartTime
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: min(elapsed / allowed, 0.99))
                        caption(elapsed < allowed
                            ? "The KVM is installing the update and restarting: about \(Int(((allowed - elapsed) / 60).rounded(.up))) min left. Don't unplug it."
                            : "Waiting for the KVM to come back… If it came back at another address, Search for KVM finds it.")
                        if elapsed >= allowed, let onSearch {
                            KVMSearchButton(
                                choices: searchChoices ?? { nil },
                                isSearching: false,
                                onSearch: onSearch,
                                controlSize: .small
                            )
                        }
                    }
                }
            case .reconnecting:
                ProgressView().progressViewStyle(.linear)
                caption("The KVM is back. Reconnecting…")
            case .idle, .finished, .failed:
                EmptyView()
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Network

/// The KVM's own network: its hostname, Ethernet (DHCP or a static address), Wi-Fi and its
/// hotspot's status. Which addresses video and audio use is this Mac's, in Settings › Network.
struct NetworkSettingsSection: View {
    @ObservedObject var model: WebUISettingsPanelModel
    @Binding var isExpanded: Bool
    let actions: WebUISettingsActions

    private static let section = WebUISettingsPanel.PanelSection.network

    var body: some View {
        DisclosureGroup(Self.section.title, isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 12) {
                HostnameRow(model: model, actions: actions, title: Self.section.rows[0])
                EthernetRow(model: model, actions: actions, title: Self.section.rows[1])
                if let wifi = model.wifi {
                    WiFiRows(model: model, actions: actions, wifi: wifi, title: Self.section.rows[2])
                    HStack {
                        Text(Self.section.rows[3])
                        Spacer()
                        Text(wifi.hotspotSummary)
                            .foregroundStyle(.secondary)
                    }
                    .help("Shown only: change the hotspot in the KVM's web page.")
                }
            }
            .padding(.top, 6)
        }
    }
}

/// The KVM's Wi-Fi as a client ("repeater" in GL.iNet's API): on or off, the network it joined,
/// the others it can see, and the ones it saved. Joining asks first, as the KVM may move to
/// another address; so do turning Wi-Fi off and forgetting the joined network while this window
/// reaches the KVM over Wi-Fi.
struct WiFiRows: View {
    @ObservedObject var model: WebUISettingsPanelModel
    let actions: WebUISettingsActions
    let wifi: GLKVMWiFiStatus
    let title: String

    /// The network chosen in Other networks, showing its password field and Join….
    @State private var chosen: GLKVMWiFiNetwork?
    @State private var password = ""
    @State private var confirmsJoin = false
    @State private var confirmsTurnOff = false
    @State private var confirmsForget: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Toggle(title, isOn: Binding(get: { wifi.clientEnabled }, set: { setEnabled($0) }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .disabled(model.isChangingWiFi)
            }
            if wifi.clientEnabled {
                joinedNetwork
                otherNetworks
            }
            savedNetworks
            status
        }
        .alert("Join \(chosen?.ssid ?? "this network")?", isPresented: $confirmsJoin) {
            Button("Join") { join() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The KVM may move to another address. Overlook reconnects to it there, or offers Search for KVM if it can't tell.")
        }
        .alert("Turn off the KVM's Wi-Fi?", isPresented: $confirmsTurnOff) {
            Button("Turn Off") { Task { await actions.setWiFiEnabled(false) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This window reaches the KVM over Wi-Fi, so it will lose the KVM until it can reach it another way, such as Ethernet.")
        }
        .alert("Forget \(confirmsForget ?? "this network")?", isPresented: Binding(
            get: { confirmsForget != nil },
            set: { if !$0 { confirmsForget = nil } }
        )) {
            Button("Forget") {
                if let ssid = confirmsForget {
                    Task { await actions.forgetWiFi(ssid: ssid) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This window reaches the KVM over this network, so it may lose the KVM.")
        }
    }

    @ViewBuilder private var joinedNetwork: some View {
        if wifi.connected, let ssid = wifi.ssid {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 14)
                    Text(ssid)
                    Spacer()
                    WiFiSignalBars(signal: wifi.signal)
                }
                if let detail = wifi.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.leading, 20)
                }
            }
        } else {
            Text("Not connected to a network.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var otherNetworks: some View {
        HStack {
            Text("Other networks")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if model.isScanningWiFi {
                ProgressView().controlSize(.small)
            } else {
                Button {
                    Task { await actions.scanWiFi() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Look for networks the KVM can see")
                .disabled(model.isChangingWiFi)
            }
        }
        let others = model.wifiNetworks.filter { !(wifi.connected && $0.ssid == wifi.ssid) }
        if others.isEmpty {
            Text(model.hasScannedWiFi ? "No other networks found." : "Click the refresh button to list the networks the KVM can see.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        ForEach(others) { network in
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    choose(network)
                } label: {
                    HStack(spacing: 6) {
                        Color.clear.frame(width: 14, height: 1)
                        Text(network.ssid)
                        Spacer()
                        if network.isSecured {
                            Image(systemName: "lock.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        WiFiSignalBars(signal: network.signal)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isChangingWiFi)
                if chosen?.ssid == network.ssid {
                    HStack {
                        if network.isSecured {
                            SecureField(isSaved(network) ? "Saved password" : "Password", text: $password)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { if canJoin(network) { confirmsJoin = true } }
                        } else {
                            Spacer()
                        }
                        Button("Join…") { confirmsJoin = true }
                            .controlSize(.small)
                            .disabled(!canJoin(network) || model.isChangingWiFi)
                    }
                    .padding(.leading, 20)
                }
            }
        }
    }

    @ViewBuilder private var savedNetworks: some View {
        if !model.savedWiFiNetworks.isEmpty {
            Text("Saved networks")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(model.savedWiFiNetworks, id: \.self) { ssid in
                HStack {
                    Color.clear.frame(width: 14, height: 1)
                    Text(ssid)
                    Spacer()
                    Button("Forget") { forget(ssid) }
                        .controlSize(.small)
                        .disabled(model.isChangingWiFi)
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        if let progress = model.wifiProgress {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(progress)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        if let error = model.wifiError {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let ssid = model.wifiLostOnJoin {
            VStack(alignment: .leading, spacing: 4) {
                Text("This window lost the KVM after it joined \(ssid), and Overlook can't tell its new address. Search for KVM finds it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let onSearch = model.searchForKVM {
                    KVMSearchButton(
                        choices: model.searchChoices ?? { nil },
                        isSearching: false,
                        onSearch: onSearch,
                        controlSize: .small
                    )
                }
            }
        }
    }

    private func isSaved(_ network: GLKVMWiFiNetwork) -> Bool {
        model.savedWiFiNetworks.contains(network.ssid)
    }

    /// A secured network needs a password unless the KVM has it saved.
    private func canJoin(_ network: GLKVMWiFiNetwork) -> Bool {
        !network.isSecured || isSaved(network) || !password.isEmpty
    }

    private func choose(_ network: GLKVMWiFiNetwork) {
        password = ""
        chosen = chosen?.ssid == network.ssid ? nil : network
    }

    private func join() {
        guard let network = chosen else { return }
        let typed = password
        chosen = nil
        password = ""
        Task { await actions.joinWiFi(ssid: network.ssid, password: typed) }
    }

    private func setEnabled(_ enabled: Bool) {
        if !enabled && actions.wifiCarriesThisWindow() {
            confirmsTurnOff = true
        } else {
            Task { await actions.setWiFiEnabled(enabled) }
        }
    }

    private func forget(_ ssid: String) {
        if wifi.connected, ssid == wifi.ssid, actions.wifiCarriesThisWindow() {
            confirmsForget = ssid
        } else {
            Task { await actions.forgetWiFi(ssid: ssid) }
        }
    }
}

/// A network's signal as the Wi-Fi symbol's bars, with the dBm on hover.
struct WiFiSignalBars: View {
    let signal: Int?

    var body: some View {
        Image(systemName: "wifi", variableValue: signal.map { Double(GLKVMWiFiStatus.signalBars($0)) / 3 } ?? 0)
            .foregroundStyle(.secondary)
            .help(signal.map { "Signal \(GLKVMWiFiStatus.signalWord($0)) (\($0) dBm)" } ?? "Signal not reported")
    }
}

/// The KVM's timezone, from the list it accepts, and its clock.
struct TimezoneRow: View {
    @ObservedObject var model: WebUISettingsPanelModel
    let actions: WebUISettingsActions
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.timezones.isEmpty {
                HStack {
                    Text(title)
                    Spacer()
                    Text(model.systemTime?.timezoneName ?? "Unknown")
                        .foregroundStyle(.secondary)
                }
            } else {
                Picker(title, selection: Binding(
                    get: { model.systemTime?.timezoneName ?? "" },
                    set: { name in Task { await actions.setTimezone(name) } }
                )) {
                    if model.systemTime?.timezoneName == nil {
                        Text("Unknown").tag("")
                    }
                    ForEach(model.timezones, id: \.self) { Text($0).tag($0) }
                }
            }
            if let date = model.systemTime?.date {
                Text("KVM time: \(Self.format(date, in: model.systemTime?.timezoneName))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    static func format(_ date: Date, in timezone: String?) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.timeZone = timezone.flatMap(TimeZone.init(identifier:)) ?? .current
        return formatter.string(from: date)
    }
}

/// The KVM's hostname, with Save.
struct HostnameRow: View {
    @ObservedObject var model: WebUISettingsPanelModel
    let actions: WebUISettingsActions
    let title: String

    @State private var draft = ""

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField("Hostname", text: $draft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 150)
                .onSubmit(save)
            Button("Save", action: save)
                .controlSize(.small)
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || draft == model.hostname)
        }
        .onAppear { draft = model.hostname ?? "" }
        .onChange(of: model.hostname) { _, name in draft = name ?? "" }
    }

    private func save() {
        let name = draft
        Task { await actions.setHostname(name) }
    }
}

/// The KVM's Ethernet: DHCP or a static address. A change is confirmed first, as it can move
/// the KVM to another address.
struct EthernetRow: View {
    @ObservedObject var model: WebUISettingsPanelModel
    let actions: WebUISettingsActions
    let title: String

    @State private var draft = GLKVMNetworkConfig(mode: .dhcp)
    @State private var confirms = false

    var body: some View {
        if model.networkConfig == nil {
            // Nothing reported: no mode to show, rather than DHCP by default.
            HStack {
                Text(title)
                Spacer()
                Text(model.networkConfigUnavailable ?? "Not reported")
                    .foregroundStyle(.secondary)
            }
        } else {
            editor
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Picker(title, selection: $draft.mode) {
                    Text("DHCP").tag(GLKVMNetworkConfig.Mode.dhcp)
                    Text("Static IP").tag(GLKVMNetworkConfig.Mode.staticIP)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if let current = model.networkConfig {
                Text(Self.summary(current))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if draft.mode == .staticIP {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                    field("IP address", text: $draft.ipAddress)
                    field("Netmask", text: $draft.netmask)
                    field("Gateway", text: $draft.gateway)
                    field("DNS 1", text: dnsBinding(0))
                    field("DNS 2", text: dnsBinding(1), placeholder: "Optional")
                }
            }
            if hasChanges {
                HStack {
                    Text(draft.isValidStatic ? "The KVM may move to another address." : "Enter IPv4 addresses and a netmask.")
                        .font(.caption)
                        .foregroundStyle(draft.isValidStatic ? Color.orange : Color.secondary)
                    Spacer()
                    if model.isApplyingNetwork {
                        ProgressView().controlSize(.small)
                    }
                    Button("Revert") { resetDraft() }
                        .controlSize(.small)
                    Button("Apply…") { confirms = true }
                        .controlSize(.small)
                        .disabled(!draft.isValidStatic || model.isApplyingNetwork)
                }
            }
        }
        .onAppear(perform: resetDraft)
        .onChange(of: model.networkConfig) { _, _ in resetDraft() }
        .alert("Change the KVM's network settings?", isPresented: $confirms) {
            Button("Apply") {
                let config = draft
                Task { await actions.applyNetworkConfig(config) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(draft.mode == .staticIP
                ? "The KVM will use \(draft.ipAddress). If this window is connected through its old address, it reconnects to the new one."
                : "The KVM will ask your router for an address, which may be a new one. If this window loses the KVM, Search for KVM… finds it.")
        }
    }

    private var hasChanges: Bool {
        guard let current = model.networkConfig else { return false }
        if draft.mode != current.mode { return true }
        guard draft.mode == .staticIP else { return false }
        return draft.ipAddress != current.ipAddress || draft.netmask != current.netmask
            || draft.gateway != current.gateway || draft.dnsServers.filter { !$0.isEmpty } != current.dnsServers
    }

    private func resetDraft() {
        draft = model.networkConfig ?? GLKVMNetworkConfig(mode: .dhcp)
    }

    private func dnsBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { draft.dnsServers.indices.contains(index) ? draft.dnsServers[index] : "" },
            set: { value in
                while draft.dnsServers.count <= index { draft.dnsServers.append("") }
                draft.dnsServers[index] = value
            }
        )
    }

    private func field(_ label: String, text: Binding<String>, placeholder: String = "") -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .font(.body.monospacedDigit())
        }
    }

    static func summary(_ config: GLKVMNetworkConfig) -> String {
        var parts = [config.mode == .dhcp ? "Now DHCP" : "Now static"]
        if !config.ipAddress.isEmpty { parts.append(config.ipAddress) }
        if !config.netmask.isEmpty { parts.append(config.netmask) }
        if !config.gateway.isEmpty { parts.append("gateway \(config.gateway)") }
        if !config.dnsServers.isEmpty { parts.append("DNS \(config.dnsServers.joined(separator: ", "))") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Advanced

struct AdvancedSettingsSection: View {
    @EnvironmentObject var connection: SessionConnection

    @ObservedObject var model: WebUISettingsPanelModel
    @Binding var isExpanded: Bool
    let actions: WebUISettingsActions

    @State private var confirmsFactoryReset = false

    var body: some View {
        DisclosureGroup(WebUISettingsPanel.PanelSection.advanced.title, isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Reset Input and Video")
                    Spacer()
                    Button("Reset") {
                        Task { await actions.resetInputAndVideo() }
                    }
                    .controlSize(.small)
                    .disabled(connection.glkvmClient == nil)
                }
                .help("Restarts the KVM's keyboard and mouse and its video streamer. Its settings stay.")

                HStack {
                    Text(WebUISettingsPanel.PanelSection.advanced.rows[0])
                    Spacer()
                    if model.isResettingKVM {
                        ProgressView().controlSize(.small)
                    }
                    Button("Reset to Factory Settings…") { confirmsFactoryReset = true }
                        .controlSize(.small)
                        .foregroundStyle(.red)
                        .disabled(connection.glkvmClient == nil || model.isResettingKVM)
                }
            }
            .padding(.top, 6)
        }
        .sheet(isPresented: $confirmsFactoryReset) {
            FactoryResetSheet(deviceName: connection.connectedDevice?.displayName ?? "the KVM") {
                Task { await actions.resetKVM() }
            }
        }
    }
}

/// The factory reset's confirmation: says what is lost, and enables Reset only once the KVM's
/// name is typed.
struct FactoryResetSheet: View {
    let deviceName: String
    let onReset: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""

    static func matches(_ typed: String, deviceName: String) -> Bool {
        typed.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(deviceName) == .orderedSame
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Reset \(deviceName) to factory settings?", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.red)
            Text("This erases the KVM's settings, its network settings, its password and its certificate, and restarts it. Overlook disconnects and forgets its sign-in. You'll need to set it up again in its web page before connecting, and it may come back at another address.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Type \(deviceName) to confirm.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField(deviceName, text: $typed)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Reset") {
                    dismiss()
                    onReset()
                }
                .tint(.red)
                .disabled(!Self.matches(typed, deviceName: deviceName))
            }
        }
        .padding()
        .frame(width: 420)
    }
}

// MARK: - The KVM's own shortcuts

/// One of the KVM's shortcuts as a row: its name, its keys as keycaps, and a send arrow. Clicking
/// it sends the keys to the target (`InputManager.sendKVMShortcut`).
struct KVMShortcutRow: View {
    let shortcut: GLKVMSystemConfigShortcut
    @ObservedObject var input: InputManager

    var body: some View {
        Button(action: { input.sendKVMShortcut(shortcut) }) {
            HStack(spacing: 6) {
                Text(shortcut.label)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(Array(shortcut.keys.enumerated()), id: \.offset) { _, key in
                    Text(KVMShortcutText.keyName(key))
                        .font(.caption)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary.opacity(0.5), lineWidth: 0.5))
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "paperplane")
                    .foregroundStyle(.tint)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .disabled(!input.canSendCtrlAltDelete)
        .help(KVMShortcutText.sendHelp(shortcut))
    }
}

enum KVMShortcutText {
    static let panelHint = "Click one to send it to the target."

    /// "<KVM>'s Shortcuts": the Keyboard menu's submenu.
    static func menuTitle(deviceName: String?) -> String {
        guard let deviceName, !deviceName.isEmpty else { return "KVM's Shortcuts" }
        return "\(deviceName)'s Shortcuts"
    }

    static func sendHelp(_ shortcut: GLKVMSystemConfigShortcut) -> String {
        "Send \(shortcut.keys.map(keyName).joined(separator: "+")) to the target"
    }

    /// A kvmd key name (a Web `KeyboardEvent.code`) as a keycap: "ControlLeft" is "Ctrl",
    /// "KeyW" is "W", "Digit1" is "1".
    static func keyName(_ key: String) -> String {
        switch key {
        case "ControlLeft", "ControlRight": return "Ctrl"
        case "AltLeft", "AltRight": return "Alt"
        case "ShiftLeft", "ShiftRight": return "Shift"
        case "MetaLeft", "MetaRight": return "Win"
        case "Delete": return "Del"
        case "Escape": return "Esc"
        case "Backspace": return "⌫"
        case "Enter": return "Enter"
        case "ArrowUp": return "↑"
        case "ArrowDown": return "↓"
        case "ArrowLeft": return "←"
        case "ArrowRight": return "→"
        case "PrintScreen": return "PrtSc"
        default:
            if key.hasPrefix("Key"), key.count == 4 { return String(key.suffix(1)) }
            if key.hasPrefix("Digit"), key.count == 6 { return String(key.suffix(1)) }
            return key
        }
    }
}

