import AppKit
import Foundation
import Testing
@testable import Overlook

/// Keyboard › Send Ctrl+Alt+Delete: ControlLeft, AltLeft and Delete down in that order, then up in
/// reverse, over the session's HID path. Greyed out unless connected, and while view only.
@MainActor
@Suite("Send Ctrl+Alt+Delete")
struct CtrlAltDeleteTests {
    let scratch = ScratchDefaults()

    private func makeInput() -> InputManager {
        let input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        input.ctrlAltDeleteHold = .zero
        return input
    }

    @Test func theKeysGoDownInOrderAndUpInReverse() {
        #expect(InputManager.pressAndRelease(InputManager.ctrlAltDeleteKeyCodes) == [
            .key(59, isDown: true), .key(58, isDown: true), .key(117, isDown: true),
            .key(117, isDown: false), .key(58, isDown: false), .key(59, isDown: false),
        ])
    }

    /// Delete is the forward delete key, not Backspace.
    @Test func theKeysAreControlAltAndForwardDelete() {
        let input = makeInput()
        #expect(InputManager.ctrlAltDeleteKeyCodes.map { input.glkvmKeyForMacKeyCode($0) } == ["ControlLeft", "AltLeft", "Delete"])
    }

    @Test func itGoesOutThroughTheKeyPath() async throws {
        let input = makeInput()
        let device = StubDevice()
        input.opensHIDSocket = false
        input.setGLKVMClient(try device.makeClient())
        var sent: [InputManager.SentInput] = []
        input.sentInputObserver = { sent.append($0) }

        let release = try #require(input.sendCtrlAltDelete())
        // The presses go out at once; the releases after the hold.
        #expect(sent == [.key(59, isDown: true), .key(58, isDown: true), .key(117, isDown: true)])
        await release.value
        #expect(sent == InputManager.pressAndRelease([59, 58, 117]))
    }

    @Test func nothingIsSentWithoutAConnection() {
        let input = makeInput()
        var sent: [InputManager.SentInput] = []
        input.sentInputObserver = { sent.append($0) }
        #expect(!input.canSendCtrlAltDelete)
        #expect(input.sendCtrlAltDelete() == nil)
        #expect(sent.isEmpty)
    }

    @Test func nothingIsSentWhileViewOnly() throws {
        let input = makeInput()
        let device = StubDevice()
        input.opensHIDSocket = false
        input.setGLKVMClient(try device.makeClient())
        var sent: [InputManager.SentInput] = []
        input.sentInputObserver = { sent.append($0) }
        input.setViewOnly(true)

        #expect(!input.canSendCtrlAltDelete)
        #expect(input.sendCtrlAltDelete() == nil)
        #expect(sent.isEmpty)
    }

    /// Like any key of the operator's own, it ends a boot-key run first, with the boot key up.
    @Test func itStopsBootKeyTapping() async throws {
        let input = makeInput()
        let device = StubDevice()
        input.opensHIDSocket = false
        input.setGLKVMClient(try device.makeClient())
        input.bootKeys.now = { 0 }
        input.bootKeys.sleep = { _ in await Task.yield() }
        input.bootKeys.start(.f2)
        #expect(input.bootKeys.isTapping)

        let release = input.sendCtrlAltDelete()
        #expect(!input.bootKeys.isTapping)
        await release?.value
        await waitForRuns(of: input.bootKeys)
    }

    @Test func theMenuItemNeedsAConnectionAndInput() {
        #expect(!KeyboardCommands.canSendCtrlAltDelete(hasSession: false, connectedDevice: nil, isViewOnly: false))
        #expect(!KeyboardCommands.canSendCtrlAltDelete(hasSession: true, connectedDevice: nil, isViewOnly: false))
        #expect(!KeyboardCommands.canSendCtrlAltDelete(hasSession: true, connectedDevice: Fixtures.device(), isViewOnly: true))
        #expect(KeyboardCommands.canSendCtrlAltDelete(hasSession: true, connectedDevice: Fixtures.device(), isViewOnly: false))
        #expect(KeyboardCommands.ctrlAltDeleteTitle == "Send Ctrl+Alt+Delete")
    }

    /// As the device sees it.
    @Test func onTheHIDSocket() async throws {
        let sockets = FakeHIDSockets()
        let device = StubDevice()
        let input = makeInput()
        let client = try device.makeClient()
        client.hidSocketTiming = .testing()
        client.makeHIDSocket = { _ in sockets.make() }
        input.setGLKVMClient(client)
        #expect(await waitUntil(timeout: .seconds(5)) {
            sockets.count > 0 && sockets.all[0].frames.contains(where: \.clearsKeyboard)
        })
        let socket = try #require(sockets.all.first)
        let before = socket.keyFrames.count

        await input.sendCtrlAltDelete()?.value

        let expected = ["ControlLeft down", "AltLeft down", "Delete down", "Delete up", "AltLeft up", "ControlLeft up"]
        #expect(await waitUntil { Array(socket.keyFrames.dropFirst(before).compactMap(\.keyText)) == expected })
        await input.shutdown()
    }
}

/// Keyboard › Send Alt+Tab, Send Windows Key and Send Caps Lock, and the KVM's own shortcuts: one
/// press and release each, by the same path and rules as Send Ctrl+Alt+Delete.
@MainActor
@Suite("Keyboard menu keys")
struct KeyboardMenuKeyTests {
    let scratch = ScratchDefaults()

    private func connectedInput() throws -> (InputManager, StubDevice) {
        let input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        input.ctrlAltDeleteHold = .zero
        let device = StubDevice()
        input.opensHIDSocket = false
        input.setGLKVMClient(try device.makeClient())
        return (input, device)
    }

    @Test func theKeysAreAltTabTheLeftWindowsKeyAndCapsLock() throws {
        let (input, _) = try connectedInput()
        #expect(InputManager.altTabKeyCodes.map { input.glkvmKeyForMacKeyCode($0) } == ["AltLeft", "Tab"])
        #expect(InputManager.windowsKeyKeyCodes.map { input.glkvmKeyForMacKeyCode($0) } == ["MetaLeft"])
        #expect(InputManager.capsLockKeyCodes.map { input.glkvmKeyForMacKeyCode($0) } == ["CapsLock"])
    }

    @Test func eachGoesDownAndUpOnce() async throws {
        let (input, _) = try connectedInput()
        var sent: [InputManager.SentInput] = []
        input.sentInputObserver = { sent.append($0) }

        await input.sendAltTab()?.value
        #expect(sent == InputManager.pressAndRelease([58, 48]))
        sent = []
        await input.sendWindowsKey()?.value
        #expect(sent == [.key(55, isDown: true), .key(55, isDown: false)])
        sent = []
        await input.sendCapsLock()?.value
        #expect(sent == [.key(57, isDown: true), .key(57, isDown: false)])
    }

    @Test func nothingGoesOutDisconnectedOrViewOnly() throws {
        let disconnected = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        #expect(disconnected.sendAltTab() == nil)
        #expect(disconnected.sendWindowsKey() == nil)
        #expect(disconnected.sendCapsLock() == nil)

        let (input, _) = try connectedInput()
        input.setViewOnly(true)
        var sent: [InputManager.SentInput] = []
        input.sentInputObserver = { sent.append($0) }
        #expect(input.sendCapsLock() == nil)
        #expect(input.sendKVMShortcut(GLKVMSystemConfigShortcut(keys: ["MetaLeft", "KeyL"], label: "Lock")) == nil)
        #expect(sent.isEmpty)
    }

    @Test func aKVMShortcutSendsItsKeysByName() async throws {
        let (input, _) = try connectedInput()
        var sent: [InputManager.SentInput] = []
        input.sentInputObserver = { sent.append($0) }
        let shortcut = GLKVMSystemConfigShortcut(keys: ["ControlLeft", "ShiftLeft", "Escape"], label: "Task Manager")

        let release = try #require(input.sendKVMShortcut(shortcut))
        #expect(sent == [
            .namedKey("ControlLeft", isDown: true), .namedKey("ShiftLeft", isDown: true), .namedKey("Escape", isDown: true),
        ])
        await release.value
        #expect(sent.suffix(3) == [
            .namedKey("Escape", isDown: false), .namedKey("ShiftLeft", isDown: false), .namedKey("ControlLeft", isDown: false),
        ])
        #expect(input.sendKVMShortcut(GLKVMSystemConfigShortcut(keys: [], label: "Empty")) == nil)
    }

    @Test func theShortcutsAreTheConnectedKVMsOnly() throws {
        let input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        let device = StubDevice()
        input.opensHIDSocket = false
        let client = try device.makeClient()
        input.setGLKVMClient(client)
        let shortcuts = [
            GLKVMSystemConfigShortcut(keys: ["ControlLeft", "AltLeft", "Delete"], label: "Ctrl+Alt+Delete"),
            GLKVMSystemConfigShortcut(keys: [], label: "Nothing"),
        ]
        input.noteKVMShortcuts(shortcuts, from: try device.makeClient())
        #expect(input.kvmShortcuts.isEmpty)

        input.noteKVMShortcuts(shortcuts, from: client)
        #expect(input.kvmShortcuts.map(\.label) == ["Ctrl+Alt+Delete"])

        input.setGLKVMClient(nil)
        #expect(input.kvmShortcuts.isEmpty)
    }

    @Test func theMenuAndRowsNameTheKeysPlainly() {
        #expect(KeyboardCommands.altTabTitle == "Send Alt+Tab")
        #expect(KeyboardCommands.windowsKeyTitle == "Send Windows Key")
        #expect(KeyboardCommands.capsLockTitle == "Send Caps Lock")
        #expect(KVMShortcutText.menuTitle(deviceName: "Rack 3") == "Rack 3's Shortcuts")
        #expect(KVMShortcutText.menuTitle(deviceName: nil) == "KVM's Shortcuts")
        #expect(["ControlLeft", "AltLeft", "Delete", "MetaLeft", "KeyL", "Digit1", "Escape", "F12"].map(KVMShortcutText.keyName)
            == ["Ctrl", "Alt", "Del", "Win", "L", "1", "Esc", "F12"])
        #expect(KVMShortcutText.sendHelp(GLKVMSystemConfigShortcut(keys: ["MetaLeft", "KeyL"], label: "Lock")) == "Send Win+L to the target")
    }
}
