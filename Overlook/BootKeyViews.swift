import AppKit
import SwiftUI

// MARK: - The No Signal overlay's button

/// "Tap Del" with an arrow, like the Connections panel's Connect: the button starts tapping the
/// chosen key (and reads "Stop tapping Del" while it runs, stopping it when clicked); the arrow
/// lists the keys, and picking one only chooses it.
struct BootKeySplitButton: View {
    @ObservedObject var tapper: BootKeyTapper

    var body: some View {
        Menu {
            Section("Boot Key") {
                ForEach(BootKey.allCases) { key in
                    Toggle(isOn: Binding(
                        get: { tapper.selectedKey == key },
                        set: { _ in tapper.select(key) }
                    )) {
                        Text(key.title)
                    }
                }
            }
        } label: {
            Text(tapper.buttonTitle)
                .lineLimit(1)
        } primaryAction: {
            if tapper.isTapping {
                tapper.stop(.operatorStopped)
            } else {
                tapper.start()
            }
        }
        .fixedSize()
        // Nothing can be tapped while the window is view only; a run can always be stopped.
        .disabled(!tapper.isStartAllowed && !tapper.isTapping)
        // A new identity whenever the label or the check mark moves: AppKit keeps the menu and
        // title it built first otherwise.
        .id("\(tapper.selectedKey.rawValue)-\(tapper.tappingKey?.rawValue ?? "idle")")
    }
}

// MARK: - The countdown strip

/// While boot-key tapping runs: a small flat strip at the bottom left of the video with the key,
/// the seconds left and a Stop link. Nothing while idle.
struct BootKeyTappingStrip: View {
    @ObservedObject var tapper: BootKeyTapper

    var body: some View {
        if let key = tapper.tappingKey {
            HStack(spacing: 6) {
                Image(systemName: "keyboard")
                Text(BootKeyTapper.stripText(key: key, secondsLeft: tapper.secondsLeft))
                    .monospacedDigit()
                Button {
                    tapper.stop(.operatorStopped)
                } label: {
                    Text("Stop")
                        .fontWeight(.semibold)
                        .underline()
                }
                .buttonStyle(.plain)
            }
            .font(.caption)
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(Color.black.opacity(0.85))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.orange.opacity(0.9), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Keyboard menu (menu bar of the app)

/// The Keyboard menu: Send Ctrl+Alt+Delete first, then Type Snippet, which lists the snippets
/// (Settings › Snippets) and ends with Edit Snippets…, then Tap Boot Key, which lists the keys
/// with a check mark on the one remembered for the key window's device; choosing one chooses it
/// and starts tapping. Stop Tapping ends a run. All act on the key window's session and are greyed
/// out unless it is connected, and Send Ctrl+Alt+Delete, the snippets and Tap Boot Key while it
/// is view only. No key equivalents: every chord kept here is one the target loses.
struct KeyboardCommands: Commands {
    @FocusedObject private var bootKeys: BootKeyTapper?
    @FocusedObject private var connection: SessionConnection?
    @FocusedObject private var inputManager: InputManager?
    /// App-wide, like Settings › Input's switch: on or off for every window.
    @ObservedObject private var inputPreferences = InputPreferences.shared
    /// One list for every window and every KVM.
    @ObservedObject private var snippets = SnippetPreferences.shared
    @Environment(\.openSettings) private var openSettings

    private var isConnected: Bool { Self.isAvailable(hasSession: bootKeys != nil, connectedDevice: connection?.connectedDevice) }

    /// Send Ctrl+Alt+Delete and the other keys: connected, and not view only.
    private var canSendKeys: Bool {
        Self.canSendCtrlAltDelete(
            hasSession: inputManager != nil,
            connectedDevice: connection?.connectedDevice,
            isViewOnly: inputManager?.isViewOnly ?? false
        )
    }

    static let ctrlAltDeleteTitle = "Send Ctrl+Alt+Delete"
    static let altTabTitle = "Send Alt+Tab"
    static let windowsKeyTitle = "Send Windows Key"
    static let capsLockTitle = "Send Caps Lock"
    static let typeSnippetTitle = "Type Snippet"
    static let editSnippetsTitle = "Edit Snippets…"
    /// Worded as a state, not an action, so its check mark reads as on or off next to Send
    /// Ctrl+Alt+Delete, which is one.
    static let macOSShortcutsTitle = "macOS Shortcuts Go to Target"

    var body: some Commands {
        CommandMenu("Keyboard") {
            Button(Self.ctrlAltDeleteTitle) {
                inputManager?.sendCtrlAltDelete()
            }
            .disabled(!canSendKeys)

            // One press and release each, like Send Ctrl+Alt+Delete; no shortcut of their own,
            // so every key combination stays the target's.
            Button(Self.altTabTitle) {
                inputManager?.sendAltTab()
            }
            .disabled(!canSendKeys)

            Button(Self.windowsKeyTitle) {
                inputManager?.sendWindowsKey()
            }
            .disabled(!canSendKeys)

            Button(Self.capsLockTitle) {
                inputManager?.sendCapsLock()
            }
            .disabled(!canSendKeys)

            // The KVM's own shortcuts, from its web page (Toolbox › Shortcut); only while the
            // connected KVM has some.
            if let input = inputManager, !input.kvmShortcuts.isEmpty {
                Menu(KVMShortcutText.menuTitle(deviceName: connection?.connectedDevice?.displayName)) {
                    ForEach(input.kvmShortcuts, id: \.self) { shortcut in
                        Button(shortcut.label) {
                            input.sendKVMShortcut(shortcut)
                        }
                    }
                }
                .disabled(!canSendKeys)
            }

            Divider()

            Menu(Self.typeSnippetTitle) {
                // By name only: a snippet's text is never shown here, and a secret one has a
                // lock after its name.
                ForEach(snippets.snippets) { snippet in
                    Button(snippet.menuTitle) {
                        inputManager?.typeSnippet(snippet)
                    }
                    .disabled(!Self.canTypeSnippet(
                        snippet,
                        hasSession: inputManager != nil,
                        connectedDevice: connection?.connectedDevice,
                        isViewOnly: inputManager?.isViewOnly ?? false
                    ))
                }
                if !snippets.snippets.isEmpty {
                    Divider()
                }
                // Available disconnected too: the snippets are this Mac's, not the window's.
                Button(Self.editSnippetsTitle) {
                    SettingsTabSelection.shared.tab = .snippets
                    openSettings()
                }
            }

            Divider()

            // The same setting as Settings › Input › Send macOS shortcuts to the target. Always
            // available: it is this Mac's, not the window's.
            Toggle(Self.macOSShortcutsTitle, isOn: Binding(
                get: { inputPreferences.sendsSystemShortcuts },
                set: { on in
                    Self.setSendsMacOSShortcuts(
                        on,
                        preferences: inputPreferences,
                        isTrusted: { AXIsProcessTrusted() },
                        requestAccess: { AccessibilityAccessModel().request() }
                    )
                }
            ))

            Divider()

            Menu("Tap Boot Key") {
                ForEach(BootKey.allCases) { key in
                    Toggle(isOn: Binding(
                        get: { bootKeys?.selectedKey == key },
                        set: { _ in bootKeys?.start(key) }
                    )) {
                        Text(key.title)
                    }
                }
            }
            // Nothing is tapped while the window is view only.
            .disabled(!isConnected || bootKeys?.isStartAllowed == false)

            Button("Stop Tapping") {
                bootKeys?.stop(.operatorStopped)
            }
            .disabled(!isConnected || bootKeys?.isTapping != true)
        }
    }

    /// Whether the menu's items are enabled: the key window has a session, and it is connected.
    static func isAvailable(hasSession: Bool, connectedDevice: KVMDevice?) -> Bool {
        hasSession && connectedDevice != nil
    }

    /// Keyboard › macOS Shortcuts Go to Target: turns the setting on or off, and when turning it on
    /// without Accessibility access, asks macOS for it (and opens the pane where the switch is),
    /// since the event tap does nothing without it.
    @MainActor
    static func setSendsMacOSShortcuts(
        _ on: Bool,
        preferences: InputPreferences,
        isTrusted: () -> Bool,
        requestAccess: () -> Void
    ) {
        preferences.sendsSystemShortcuts = on
        if on, !isTrusted() {
            requestAccess()
        }
    }

    /// Whether Send Ctrl+Alt+Delete is enabled: connected, and not view only.
    static func canSendCtrlAltDelete(hasSession: Bool, connectedDevice: KVMDevice?, isViewOnly: Bool) -> Bool {
        isAvailable(hasSession: hasSession, connectedDevice: connectedDevice) && !isViewOnly
    }

    /// Whether a snippet's item under Type Snippet is enabled: connected, not view only, and the
    /// snippet has something to type.
    static func canTypeSnippet(_ snippet: Snippet, hasSession: Bool, connectedDevice: KVMDevice?, isViewOnly: Bool) -> Bool {
        canSendCtrlAltDelete(hasSession: hasSession, connectedDevice: connectedDevice, isViewOnly: isViewOnly)
            && snippet.canBeTyped
    }
}
