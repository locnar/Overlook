import Foundation
import Testing
@testable import Overlook

@Suite("Paste parts")
struct PastePartsTests {
    @Test func asciiIsSplitAtTheLimitAndJoinsBackUnchanged() {
        let text = String(repeating: "abcdefghij", count: 110)  // 1,100 characters
        let parts = RemotePasteQueue.parts(of: text, maxScalars: 512)

        #expect(parts.map(\.count) == [512, 512, 76])
        #expect(parts.joined() == text)
    }

    @Test func shortTextIsOnePart() {
        #expect(RemotePasteQueue.parts(of: "ls -la", maxScalars: 512) == ["ls -la"])
        #expect(RemotePasteQueue.parts(of: "", maxScalars: 512).isEmpty)
    }

    @Test func emojiAndCombiningMarksAreNeverSplit() {
        let family = "👨‍👩‍👧"  // five code points, one character
        let flag = "🇩🇪"  // two code points
        let accented = "e\u{0301}"  // e + combining acute
        let text = "ab" + family + flag + accented + "z"
        let parts = RemotePasteQueue.parts(of: text, maxScalars: 4)

        #expect(parts.joined() == text)
        #expect(parts.contains(family))
        for part in parts {
            // Within the limit, unless it is one character longer than the limit on its own.
            #expect(part.unicodeScalars.count <= 4 || part.count == 1)
        }
        #expect(parts == ["ab", family, flag + accented, "z"])
    }

    @Test func aCRLFIsNeverSplit() {
        let text = "a\r\nb\r\nc"
        let parts = RemotePasteQueue.parts(of: text, maxScalars: 2)

        #expect(parts == ["a", "\r\n", "b", "\r\n", "c"])
        #expect(!parts.contains { $0.hasSuffix("\r") || $0.hasPrefix("\n") })
    }

    @Test func partsCountCodePointsTheWayTheDeviceDoes() {
        // 300 two-code-point characters are 600 code points: two parts at 512.
        let text = String(repeating: "🇩🇪", count: 300)
        let parts = RemotePasteQueue.parts(of: text, maxScalars: 512)

        #expect(parts.map { $0.unicodeScalars.count } == [512, 88])
        #expect(parts.joined() == text)
    }
}

/// Pastes through an input manager connected to a stubbed device.
@MainActor
@Suite("Remote paste")
struct RemotePasteTests {
    let scratch = ScratchDefaults()
    let device = StubDevice()
    let input: InputManager

    init() throws {
        input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        // No HID socket: these tests are about the HTTP print path only.
        input.opensHIDSocket = false
        input.setGLKVMClient(try device.makeClient())
    }

    private var prints: [StubDevice.Request] {
        device.requests(to: "/api/hid/print")
    }

    @Test func printSendsLimitZeroSoTheDeviceDoesNotTruncate() async throws {
        let client = try device.makeClient()
        try await client.hidPrint(text: "hello", keymap: "en-us")

        let request = try #require(device.requests(to: "/api/hid/print").first)
        #expect(request.method == "POST")
        #expect(request.query["limit"] == "0")
        #expect(request.query["keymap"] == "en-us")
        #expect(request.bodyText == "hello")
    }

    @Test func printSendsSlowOnlyWhenAsked() async throws {
        let client = try device.makeClient()
        try await client.hidPrint(text: "a")
        try await client.hidPrint(text: "b", slow: true)

        let requests = device.requests(to: "/api/hid/print")
        #expect(requests.count == 2)
        #expect(requests.first?.query["slow"] == nil)
        #expect(requests.last?.query["slow"] == "true")
    }

    @Test func printRequestsHaveTheirOwnLongTimeoutSession() throws {
        let client = try device.makeClient()
        let print = client.printURLSession.session.configuration
        let ordinary = client.urlSession.session.configuration

        #expect(client.printURLSession !== client.urlSession)
        #expect(print.timeoutIntervalForRequest == GLKVMClient.printRequestTimeout)
        #expect(print.timeoutIntervalForResource == GLKVMClient.printResourceTimeout)
        #expect(ordinary.timeoutIntervalForRequest == 15)
        #expect(ordinary.timeoutIntervalForResource == 30)
    }

    @Test func aLongPasteArrivesWholeAndInOrder() async throws {
        var text = ""
        for line in 1...400 {
            text += "line \(line): naïve café 👍 \r\n"
        }
        text += "end"
        let paste = try #require(input.pasteToRemote(text))
        await paste.value

        #expect(prints.count > 1)
        #expect(prints.allSatisfy { $0.query["limit"] == "0" })
        #expect(prints.allSatisfy { $0.body.count > 0 && $0.bodyText.unicodeScalars.count <= RemotePasteQueue.maxScalarsPerPart })
        #expect(prints.map(\.bodyText).joined() == text)
        #expect(input.isPasteIdle)
    }

    @Test func aSecondPasteWaitsForTheFirst() async throws {
        let latch = Latch()
        device.setHandler { request in
            if request.path == "/api/hid/print", request.bodyText == "first" {
                await latch.wait()
            }
            return .ok()
        }

        let first = try #require(input.pasteToRemote("first"))
        #expect(await waitUntil { prints.count == 1 })
        let second = try #require(input.pasteToRemote("second"))
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(prints.map(\.bodyText) == ["first"])

        await latch.open()
        await first.value
        await second.value
        #expect(prints.map(\.bodyText) == ["first", "second"])
    }

    @Test func aDisconnectStopsAPasteMidway() async throws {
        let latch = Latch()
        device.setHandler { request in
            if request.path == "/api/hid/print" {
                await latch.wait()
            }
            return .ok()
        }
        let text = String(repeating: "x", count: RemotePasteQueue.maxScalarsPerPart * 3)

        let paste = try #require(input.pasteToRemote(text))
        let queued = try #require(input.pasteToRemote("queued behind it"))
        #expect(await waitUntil { prints.count == 1 })

        input.setGLKVMClient(nil)
        await paste.value
        await queued.value

        // The part being typed was cancelled (its connection closed, which stops kvmd typing),
        // and nothing after it went out.
        #expect(await waitUntil { device.cancelledRequests.contains { $0.path == "/api/hid/print" } })
        #expect(prints.count == 1)
        #expect(input.isPasteIdle)
        await latch.open()
    }

    // MARK: - Large pastes and Stop

    @Test func aLargePasteIsHeldUntilConfirmed() async throws {
        let text = String(repeating: "x", count: InputManager.largePasteThreshold + 1)

        input.requestPaste(text)
        #expect(input.pendingLargePaste?.characterCount == InputManager.largePasteThreshold + 1)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(prints.isEmpty)

        input.confirmLargePaste()
        #expect(input.pendingLargePaste == nil)
        #expect(await waitUntil { prints.map(\.bodyText).joined() == text })
    }

    @Test func aCancelledLargePasteSendsNothing() async throws {
        input.requestPaste(String(repeating: "x", count: InputManager.largePasteThreshold + 1))
        input.cancelLargePaste()
        input.confirmLargePaste()  // nothing left to confirm

        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(prints.isEmpty)
        #expect(input.pendingLargePaste == nil)
    }

    @Test func aPasteAtTheThresholdIsNotAsked() async throws {
        input.requestPaste(String(repeating: "x", count: InputManager.largePasteThreshold))
        #expect(input.pendingLargePaste == nil)
        #expect(await waitUntil { !prints.isEmpty })
    }

    @Test func aDisconnectDropsAHeldPaste() {
        input.requestPaste(String(repeating: "x", count: InputManager.largePasteThreshold + 1))
        input.setGLKVMClient(nil)
        #expect(input.pendingLargePaste == nil)
    }

    @Test func progressIsShownAndStopEndsThePaste() async throws {
        let latch = Latch()
        device.setHandler { request in
            if request.path == "/api/hid/print", request.bodyText.hasPrefix("y") {
                await latch.wait()
            }
            return .ok()
        }
        let part = RemotePasteQueue.maxScalarsPerPart
        let text = String(repeating: "x", count: part) + String(repeating: "y", count: part) + "z"

        let paste = try #require(input.pasteToRemote(text))
        #expect(await waitUntil { input.pasteProgress?.partsDone == 1 })
        #expect(input.pasteProgress?.partCount == 3)
        #expect(input.pasteProgress?.characterCount == part * 2 + 1)

        input.stopPaste()
        await paste.value
        #expect(input.pasteProgress == nil)
        #expect(await waitUntil { device.cancelledRequests.contains { $0.path == "/api/hid/print" } })
        #expect(prints.count == 2)
        await latch.open()
    }

    @Test func progressEndsWhenThePasteIsDone() async throws {
        let paste = try #require(input.pasteToRemote("hello"))
        await paste.value
        #expect(input.pasteProgress == nil)
    }

    @Test func theNoticeAndTheQuestionSayHowMuch() {
        #expect(InputManager.typingTimeDescription(characters: 2_500) == "25 seconds")
        #expect(InputManager.typingTimeDescription(characters: 6_000) == "1 minute")
        #expect(InputManager.typingTimeDescription(characters: 12_345) == "3 minutes")
        let progress = RemotePasteQueue.Progress(characterCount: 12_345, partCount: 25, partsDone: 1)
        #expect(PasteProgressView.title(for: progress) == "Pasting \(512.formatted()) of \(12_345.formatted()) characters")
        #expect(PasteProgressView.title(for: RemotePasteQueue.Progress(characterCount: 5, partCount: 1, partsDone: 0)) == "Pasting 5 characters")
    }

    // MARK: - Typing slowly

    @Test func aPasteGoesAtFullSpeedUnlessAskedOtherwise() async throws {
        let paste = try #require(input.pasteToRemote("fast"))
        await paste.value
        let slow = try #require(input.pasteToRemote("slow", slowly: true))
        await slow.value

        #expect(prints.map(\.bodyText) == ["fast", "slow"])
        #expect(prints.map { $0.query["slow"] } == [nil, "true"])
    }

    /// A slow paste is sent in smaller parts, every one of them slow, and arrives whole.
    @Test func aLongSlowPasteIsSlowInEveryPart() async throws {
        let text = String(repeating: "abcdefghij", count: 30)
        let paste = try #require(input.pasteToRemote(text, slowly: true))
        await paste.value

        #expect(prints.count == 3)
        #expect(prints.allSatisfy { $0.query["slow"] == "true" && $0.query["limit"] == "0" })
        #expect(prints.allSatisfy { $0.bodyText.unicodeScalars.count <= RemotePasteQueue.maxScalarsPerSlowPart })
        #expect(prints.map(\.bodyText).joined() == text)
    }

    /// A held large paste keeps "slowly" until it is confirmed.
    @Test func aConfirmedLargeSlowPasteIsSlow() async throws {
        let text = String(repeating: "x", count: InputManager.largePasteThreshold + 1)
        input.requestPaste(text, slowly: true)
        #expect(input.pendingLargePaste?.slowly == true)
        input.confirmLargePaste()
        #expect(await waitUntil { prints.map(\.bodyText).joined() == text })
        #expect(prints.allSatisfy { $0.query["slow"] == "true" })
    }

    /// The connected KVM set to always type slowly makes every paste slow; another KVM, or none
    /// saved, does not.
    @Test func aKVMSetToTypeSlowlyTypesEveryPasteSlowly() async throws {
        input.slowTypingPreferences.setAlwaysTypesSlowly(true, deviceID: "saved-a")

        input.setTypingDevice(id: "saved-a", isSaved: true)
        #expect(input.kvmAlwaysTypesSlowly)
        await input.pasteToRemote("one")?.value

        input.setTypingDevice(id: "saved-b", isSaved: true)
        #expect(!input.kvmAlwaysTypesSlowly)
        await input.pasteToRemote("two")?.value

        // Not saved: no setting of its own, whatever its id.
        input.setTypingDevice(id: "saved-a", isSaved: false)
        #expect(!input.kvmAlwaysTypesSlowly)
        await input.pasteToRemote("three")?.value

        #expect(prints.map { $0.query["slow"] } == ["true", nil, nil])
    }

    @Test func theSlowPastesProgressCountsItsSmallerParts() {
        let progress = RemotePasteQueue.Progress(characterCount: 300, partCount: 3, partsDone: 1, scalarsPerPart: RemotePasteQueue.maxScalarsPerSlowPart)
        #expect(PasteProgressView.title(for: progress) == "Pasting 128 of 300 characters")
    }

    @Test func nothingIsPastedWithoutADeviceOrText() throws {
        #expect(input.pasteToRemote("   \n") == nil)
        input.setGLKVMClient(nil)
        #expect(input.pasteToRemote("hello") == nil)
    }
}

/// Slow typing: which pastes and snippets go with `slow=true`, and the per-KVM setting.
@MainActor
@Suite("Typing slowly")
struct TypingPaceTests {
    let scratch = ScratchDefaults()

    @Test func anyOneReasonIsEnough() {
        #expect(!TypingPace.isSlow(kvmAlwaysTypesSlowly: false))
        #expect(TypingPace.isSlow(pastesSlowly: true, kvmAlwaysTypesSlowly: false))
        #expect(TypingPace.isSlow(snippetTypesSlowly: true, kvmAlwaysTypesSlowly: false))
        #expect(TypingPace.isSlow(kvmAlwaysTypesSlowly: true))
        #expect(TypingPace.isSlow(pastesSlowly: true, snippetTypesSlowly: true, kvmAlwaysTypesSlowly: true))
        #expect(!TypingPace.isSlow(pastesSlowly: false, snippetTypesSlowly: false, kvmAlwaysTypesSlowly: false))
    }

    @Test func eachKVMKeepsItsOwnSetting() {
        let preferences = SlowTypingPreferences(defaults: scratch.defaults)
        #expect(SlowTypingPreferences.defaultsKey == "overlook.slow_typing.v1")
        #expect(!preferences.alwaysTypesSlowly(deviceID: "saved-a"))

        preferences.setAlwaysTypesSlowly(true, deviceID: "saved-a")
        preferences.setAlwaysTypesSlowly(true, deviceID: "saved-a")
        #expect(preferences.alwaysTypesSlowly(deviceID: "saved-a"))
        #expect(!preferences.alwaysTypesSlowly(deviceID: "saved-b"))
        #expect(scratch.defaults.dictionary(forKey: SlowTypingPreferences.defaultsKey) as? [String: String] == ["saved-a": "on"])

        // Kept on this Mac: another reader of the same defaults sees it.
        #expect(SlowTypingPreferences(defaults: scratch.defaults).alwaysTypesSlowly(deviceID: "saved-a"))

        preferences.setAlwaysTypesSlowly(false, deviceID: "saved-a")
        #expect(!preferences.alwaysTypesSlowly(deviceID: "saved-a"))
        #expect(scratch.defaults.dictionary(forKey: SlowTypingPreferences.defaultsKey) as? [String: String] == [:])
    }
}

@MainActor
@Suite("Command tap per KVM")
struct CommandTapPreferencesTests {
    let scratch = ScratchDefaults()

    @Test func onUntilTurnedOffForThatKVM() {
        let preferences = CommandTapPreferences(defaults: scratch.defaults)
        #expect(CommandTapPreferences.defaultsKey == "overlook.command_tap.v1")
        #expect(preferences.tapsWindowsKey(deviceID: "saved-a"))

        preferences.setTapsWindowsKey(false, deviceID: "saved-a")
        #expect(!preferences.tapsWindowsKey(deviceID: "saved-a"))
        #expect(preferences.tapsWindowsKey(deviceID: "saved-b"))
        #expect(scratch.defaults.dictionary(forKey: CommandTapPreferences.defaultsKey) as? [String: String] == ["saved-a": "off"])
        #expect(!CommandTapPreferences(defaults: scratch.defaults).tapsWindowsKey(deviceID: "saved-a"))

        preferences.setTapsWindowsKey(true, deviceID: "saved-a")
        #expect(preferences.tapsWindowsKey(deviceID: "saved-a"))
        #expect(scratch.defaults.dictionary(forKey: CommandTapPreferences.defaultsKey) as? [String: String] == [:])
    }

    @Test func theEditSheetStartsOnAndShowsTheSavedChoice() {
        #expect(DeviceEditModel(device: Fixtures.device(nickname: "Desk")).tapsWindowsKeyForCommand)
        #expect(!DeviceEditModel(device: Fixtures.device(nickname: "Desk"), tapsWindowsKeyForCommand: false).tapsWindowsKeyForCommand)
    }
}

