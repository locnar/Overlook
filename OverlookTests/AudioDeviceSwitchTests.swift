import CoreAudio
import Foundation
import os
import Testing
@testable import Overlook

/// A clock and scheduler tests move by hand: `schedule` records a timer, `advance(to:)` fires
/// every timer that is due, in deadline order.
@MainActor
final class ManualAudioClock {
    /// Read from any thread: libwebrtc's worker thread can close the units (and so ask the
    /// tracker the time) when a manager goes away.
    private nonisolated let time = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)
    private var timers: [(id: Int, deadline: TimeInterval, fire: @MainActor () -> Void)] = []
    private var nextID = 0

    var now: TimeInterval {
        get { time.withLock { $0 } }
        set { time.withLock { $0 = newValue } }
    }

    var pendingTimers: Int { timers.count }

    nonisolated func makeNow() -> () -> TimeInterval {
        let time = self.time
        return { time.withLock { $0 } }
    }

    func schedule(_ delay: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> () -> Void {
        nextID += 1
        let id = nextID
        timers.append((id, now + delay, fire))
        return { [weak self] in
            MainActor.assumeIsolated { self?.timers.removeAll { $0.id == id } }
        }
    }

    func advance(to time: TimeInterval) {
        while let next = timers.filter({ $0.deadline <= time }).min(by: { $0.deadline < $1.deadline }) {
            timers.removeAll { $0.id == next.id }
            now = next.deadline
            next.fire()
        }
        now = time
    }

    func advance(by delta: TimeInterval) {
        advance(to: now + delta)
    }
}

// MARK: - Waiting for device changes to settle

@Suite("Audio device change settling")
@MainActor
struct AudioDeviceChangeSettlingTests {
    let clock = ManualAudioClock()
    let tracker: AudioOwnChangeTracker
    let settler: AudioDeviceChangeSettler
    let fired = Counter()

    final class Counter {
        var count = 0
        var times: [TimeInterval] = []
    }

    init() {
        tracker = AudioOwnChangeTracker(quietPeriod: 1.0, now: clock.makeNow())
        settler = AudioDeviceChangeSettler(
            tracker: tracker,
            settleDelay: 0.75,
            now: clock.makeNow(),
            schedule: clock.schedule
        )
        let clock = self.clock
        let fired = self.fired
        settler.onSettled = {
            fired.count += 1
            fired.times.append(clock.now)
        }
    }

    @Test func theDefaultWaitIsThreeQuartersOfASecond() {
        #expect(AudioDeviceChangeSettler.defaultSettleDelay == 0.75)
    }

    @Test func oneEventActsOnceTheWaitEnds() {
        #expect(settler.noteHardwareEvent() == .waiting)
        clock.advance(to: 0.74)
        #expect(fired.count == 0)
        clock.advance(to: 0.75)
        #expect(fired.count == 1)
        clock.advance(to: 10)
        #expect(fired.count == 1)
    }

    /// An AirPods connect raises the device list, the default output and the default input, close
    /// together and sometimes twice: one move for all of it, after the last.
    @Test func aBurstOfEventsActsOnceAfterTheLast() {
        for time in [0.0, 0.1, 0.3, 0.6, 1.2] {
            clock.advance(to: time)
            #expect(settler.noteHardwareEvent() == .waiting)
        }
        clock.advance(to: 1.94)
        #expect(fired.count == 0)
        clock.advance(to: 5)
        #expect(fired.count == 1)
        #expect(fired.times == [1.95])
        #expect(clock.pendingTimers == 0)
    }

    @Test func twoSeparateChangesActTwice() {
        settler.noteHardwareEvent()
        clock.advance(to: 2)
        settler.noteHardwareEvent()
        clock.advance(to: 4)
        #expect(fired.times == [0.75, 2.75])
    }

    @Test func cancelDropsTheWait() {
        settler.noteHardwareEvent()
        #expect(settler.isWaiting)
        settler.cancel()
        #expect(!settler.isWaiting)
        clock.advance(to: 5)
        #expect(fired.count == 0)
    }

    // MARK: Our own audio setup

    /// Opening the microphone can make macOS reshuffle devices. While our own setup runs, and for
    /// the quiet period after, an event starts no wait of its own; one check follows at the end of
    /// the quiet period, however many events came in.
    @Test func eventsDuringOurOwnSetupAreIgnored() {
        tracker.begin()
        #expect(settler.noteHardwareEvent() == .ignoredOwnChange)
        clock.advance(to: 0.5)
        #expect(settler.noteHardwareEvent() == .ignoredOwnChange)
        tracker.end()
        clock.advance(to: 0.9)
        #expect(settler.noteHardwareEvent() == .ignoredOwnChange)
        clock.advance(to: 1.2)
        #expect(settler.noteHardwareEvent() == .ignoredOwnChange)
        clock.advance(to: 1.49)
        #expect(fired.count == 0)
        clock.advance(to: 10)
        #expect(fired.times == [1.5])
    }

    @Test func eventsJustAfterOurOwnSetupAreIgnored() {
        tracker.begin()
        tracker.end()
        clock.advance(to: 0.99)
        #expect(settler.noteHardwareEvent() == .ignoredOwnChange)
        clock.advance(to: 1.0)
        #expect(settler.noteHardwareEvent() == .waiting)
    }

    /// A setup that is still running when a wait ends postpones the check until it is done.
    @Test func aWaitEndingDuringOurOwnSetupWaitsItOut() {
        settler.noteHardwareEvent()
        clock.advance(to: 0.5)
        tracker.begin()
        clock.advance(to: 3)
        #expect(fired.count == 0)
        tracker.end()
        clock.advance(to: 3.9)
        #expect(fired.count == 0)
        clock.advance(to: 10)
        #expect(fired.times == [4.0])
    }

    @Test func noEventMeansNothingHappens() {
        tracker.begin()
        tracker.end()
        clock.advance(to: 10)
        #expect(fired.count == 0)
        #expect(clock.pendingTimers == 0)
    }
}

// MARK: - Moving the audio units

@Suite("Audio device switch")
struct AudioDeviceSwitchTests {
    let fake = FakeAudioHardware()
    let log = RecordingConnectionLog()
    let delegate = FakeAudioDeviceDelegate()

    private func makeDevice(
        tracker: AudioOwnChangeTracker? = nil,
        outputUID: String? = nil
    ) -> WebRTCAudioDevice {
        let device = WebRTCAudioDevice(
            inputDeviceUID: nil,
            outputDeviceUID: outputUID,
            hardware: fake.hardware,
            log: log,
            ownChanges: tracker
        )
        #expect(device.initialize(with: delegate))
        return device
    }

    /// Playout and capture both running, as in a session with audio and the microphone on.
    private func makeRunningDevice(tracker: AudioOwnChangeTracker? = nil) -> WebRTCAudioDevice {
        let device = makeDevice(tracker: tracker)
        #expect(device.initializePlayout())
        #expect(device.startPlayout())
        #expect(device.initializeRecording())
        #expect(device.startRecording())
        return device
    }

    @Test func nothingChangedMovesNothing() {
        let device = makeRunningDevice()
        let created = fake.created.count
        let result = device.moveUnitsToCurrentDevices()
        #expect(result.attempted.isEmpty)
        #expect(!result.failed)
        #expect(fake.created.count == created)
        #expect(fake.disposed.isEmpty)
        #expect(!log.messages.contains { $0.contains("switched") })
    }

    @Test func aNewDefaultOutputMovesPlayoutInPlace() throws {
        let device = makeRunningDevice()
        let oldUnits = fake.created
        fake.currentOutput = FakeAudioHardware.airPodsOutput

        let result = device.moveUnitsToCurrentDevices()

        #expect(result.attempted.output == .init(from: FakeAudioHardware.outputDevice, to: FakeAudioHardware.airPodsOutput))
        #expect(result.attempted.input == nil)
        #expect(!result.failed)
        #expect(device.activeOutputDeviceID == FakeAudioHardware.airPodsOutput)
        #expect(device.isPlaying)
        #expect(device.isPlayoutInitialized)
        // The old playout unit is closed; capture is left alone.
        #expect(fake.disposed == [oldUnits[0]])
        #expect(device.activeInputDeviceID == FakeAudioHardware.inputDevice)
        #expect(device.isRecording)
        #expect(fake.liveUnits.count == 2)
        #expect(log.messages.contains(
            "Audio output device switched: device 41 \"Fake Speakers\" → device 43 \"Fake AirPods\" (system default changed)"
        ))
        #expect(log.errors.isEmpty)
    }

    @Test func aNewDefaultInputMovesCaptureInPlace() {
        let device = makeRunningDevice()
        fake.currentInput = FakeAudioHardware.airPodsInput
        let result = device.moveUnitsToCurrentDevices()
        #expect(result.attempted.input == .init(from: FakeAudioHardware.inputDevice, to: FakeAudioHardware.airPodsInput))
        #expect(device.activeInputDeviceID == FakeAudioHardware.airPodsInput)
        #expect(device.isRecording)
        #expect(device.hasInputBuffer)
        #expect(device.activeOutputDeviceID == FakeAudioHardware.outputDevice)
        #expect(log.messages.contains(
            "Audio input device switched: device 42 \"Fake Microphone\" → device 44 \"Fake AirPods Microphone\" (system default changed)"
        ))
    }

    @Test func aUnitThatWasNotRunningIsNotStarted() {
        let device = makeDevice()
        #expect(device.initializePlayout())
        fake.currentOutput = FakeAudioHardware.airPodsOutput
        _ = device.moveUnitsToCurrentDevices()
        #expect(device.isPlayoutInitialized)
        #expect(!device.isPlaying)
        #expect(fake.startCalls == 0)
    }

    /// A direction that never set up (microphone off) is not opened by a device change.
    @Test func anUnusedDirectionStaysClosed() {
        let device = makeDevice()
        #expect(device.initializePlayout())
        fake.currentInput = FakeAudioHardware.airPodsInput
        let result = device.moveUnitsToCurrentDevices()
        #expect(result.attempted.isEmpty)
        #expect(!device.hasRecordingUnit)
    }

    @Test func aNewSampleRateIsReportedToWebRTC() {
        let device = makeRunningDevice()
        fake.deviceRates[FakeAudioHardware.airPodsOutput] = 24_000
        fake.currentOutput = FakeAudioHardware.airPodsOutput
        _ = device.moveUnitsToCurrentDevices()
        #expect(device.deviceOutputSampleRate == 24_000)
        #expect(delegate.outputParameterChanges == 1)
        #expect(delegate.inputParameterChanges == 0)
    }

    @Test func theSameSampleRateIsNotReported() {
        let device = makeRunningDevice()
        fake.currentOutput = FakeAudioHardware.airPodsOutput
        _ = device.moveUnitsToCurrentDevices()
        #expect(delegate.outputParameterChanges == 0)
    }

    @Test func aFailedMoveIsLoggedAndTriedAgainOnTheNextChange() {
        let device = makeRunningDevice()
        fake.currentOutput = FakeAudioHardware.airPodsOutput
        fake.initializeStatus = kAudioUnitErr_FailedInitialization

        let failed = device.moveUnitsToCurrentDevices()
        #expect(failed.failed)
        #expect(!device.hasPlayoutUnit)
        #expect(!device.isPlaying)
        #expect(log.errors.contains(
            "Audio output device switch failed: device 41 \"Fake Speakers\" → device 43 \"Fake AirPods\"; playback stays off until the next device change"
        ))

        fake.initializeStatus = noErr
        let retried = device.moveUnitsToCurrentDevices()
        #expect(retried.attempted.output == .init(from: FakeAudioHardware.outputDevice, to: FakeAudioHardware.airPodsOutput))
        #expect(!retried.failed)
        #expect(device.activeOutputDeviceID == FakeAudioHardware.airPodsOutput)
        // It was playing before the failed move, so it plays again.
        #expect(device.isPlaying)
    }

    @Test func aDeviceChosenInSettingsSaysSo() {
        let device = makeDevice(outputUID: "usb-dac")
        #expect(device.initializePlayout())
        fake.currentOutput = FakeAudioHardware.airPodsOutput
        _ = device.moveUnitsToCurrentDevices()
        #expect(log.messages.contains { $0.hasSuffix("(device chosen in Settings added or removed)") })
    }

    @Test func movingGoesThroughLibWebRTCsThread() {
        let device = makeRunningDevice()
        fake.currentOutput = FakeAudioHardware.airPodsOutput
        var result: AudioDeviceSwitchResult?
        device.moveToCurrentDevices { result = $0 }
        #expect(result?.attempted.output?.to == FakeAudioHardware.airPodsOutput)
    }

    /// Opening, starting, stopping and closing units all count as our own change, so the device
    /// events that follow are not taken for the operator's.
    @Test @MainActor func ourOwnUnitWorkMarksTheTracker() {
        let clock = ManualAudioClock()
        let tracker = AudioOwnChangeTracker(quietPeriod: 1.0, now: clock.makeNow())
        let device = makeDevice(tracker: tracker)
        #expect(tracker.suppressedUntil() == nil)

        #expect(device.initializeRecording())
        #expect(tracker.suppressedUntil() == 1.0)
        clock.advance(to: 5)
        #expect(tracker.suppressedUntil() == nil)
        #expect(device.startRecording())
        #expect(tracker.suppressedUntil() == 6.0)

        clock.advance(to: 10)
        fake.currentInput = FakeAudioHardware.airPodsInput
        _ = device.moveUnitsToCurrentDevices()
        #expect(tracker.suppressedUntil() == 11.0)

        clock.advance(to: 20)
        #expect(device.terminateDevice())
        #expect(tracker.suppressedUntil() == 21.0)
    }
}

// MARK: - A device change never reconnects the session

@Suite("Audio device change keeps the session")
@MainActor
struct AudioDeviceChangeKeepsSessionTests {
    let scratch = ScratchDefaults()
    let fake = FakeAudioHardware()
    let delegate = FakeAudioDeviceDelegate()
    let clock = ManualAudioClock()
    let connectionLog = ConnectionLog.inMemory()
    let manager: WebRTCManager
    let recorder = Recorder()

    final class Recorder {
        var hidPrepared = 0
        var stallReconnects: [String] = []
        var moves: [AudioDeviceSwitchResult] = []
    }

    init() {
        let tracker = AudioOwnChangeTracker(quietPeriod: 1.0, now: clock.makeNow())
        manager = WebRTCManager(
            audioPreferences: AudioPreferences(defaults: scratch.defaults),
            networkPreferences: NetworkPreferences(defaults: scratch.defaults),
            log: SessionLog(destination: connectionLog),
            audioHardware: fake.hardware,
            audioOwnChanges: tracker
        )
        manager.audioDeviceSettler = AudioDeviceChangeSettler(
            tracker: tracker,
            now: clock.makeNow(),
            schedule: clock.schedule
        )
        let recorder = self.recorder
        manager.prepareReconnect = { recorder.hidPrepared += 1 }
        manager.startStallReconnect = { reason in
            recorder.stallReconnects.append(reason)
            return true
        }
        manager.onAudioDevicesMovedForTesting = { recorder.moves.append($0) }
    }

    /// Stands in for libwebrtc having started playout and capture for a live session.
    private func startAudio() throws -> WebRTCAudioDevice {
        let device = try #require(manager.audioDeviceForTesting)
        // libwebrtc's own delegate hops to its worker thread; this one runs the work inline.
        #expect(device.initialize(with: delegate))
        #expect(device.initializePlayout())
        #expect(device.startPlayout())
        #expect(device.initializeRecording())
        #expect(device.startRecording())
        return device
    }

    /// The move's completion hops to the main actor in a task of its own.
    private func waitForMoves(_ count: Int) async {
        let deadline = Date().addingTimeInterval(5)
        while recorder.moves.count < count, Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    @Test func anAirPodsConnectMovesTheAudioAndNothingElse() async throws {
        let device = try startAudio()
        let generation = manager.connectionGenerationForTesting
        clock.advance(to: 5)

        // AirPods connect: the device list, then both defaults, some twice.
        fake.currentOutput = FakeAudioHardware.airPodsOutput
        for time in [5.0, 5.05, 5.1, 5.3, 5.4] {
            clock.advance(to: time)
            manager.audioHardwareChanged()
        }
        clock.advance(to: 10)
        await waitForMoves(1)

        #expect(recorder.moves.count == 1)
        #expect(recorder.moves.first?.attempted.output?.to == FakeAudioHardware.airPodsOutput)
        #expect(device.activeOutputDeviceID == FakeAudioHardware.airPodsOutput)
        // The session is untouched: same audio device (no new factory), same connection
        // generation (no teardown or connect), no reconnect of any kind, HID never asked for.
        #expect(manager.audioDeviceForTesting === device)
        #expect(manager.connectionGenerationForTesting == generation)
        #expect(manager.telemetry.snapshot.sessionReconnectCount == 0)
        #expect(recorder.hidPrepared == 0)
        #expect(recorder.stallReconnects.isEmpty)
        #expect(manager.lastDisconnectReason == nil)
    }

    /// The loop seen on 2026-12-07: our own capture setup makes macOS raise device events. They
    /// are ignored while it runs and just after, and the one check that follows finds the units
    /// already on the right devices, so nothing moves and nothing restarts.
    @Test func eventsFromOurOwnSetupMoveNothing() async throws {
        let device = try startAudio()
        let created = fake.created.count
        // The capture setup above ran at t=0, so events now are inside its quiet period.
        clock.advance(to: 0.4)
        manager.audioHardwareChanged()
        manager.audioHardwareChanged()
        clock.advance(to: 10)
        await waitForMoves(1)

        #expect(recorder.moves.count == 1)
        #expect(recorder.moves.first?.attempted.isEmpty == true)
        #expect(fake.created.count == created)
        #expect(fake.disposed.isEmpty)
        #expect(device.isPlaying)
        #expect(device.isRecording)
        #expect(manager.telemetry.snapshot.sessionReconnectCount == 0)
    }

    @Test func aChangeBeforeAnyAudioRunsDoesNothing() async {
        manager.audioHardwareChanged()
        clock.advance(to: 10)
        await waitForMoves(1)
        #expect(recorder.moves.first?.attempted.isEmpty == true)
        #expect(manager.telemetry.snapshot.sessionReconnectCount == 0)
    }

    @Test func theSwitchReachesTheConnectionLog() async throws {
        _ = try startAudio()
        clock.advance(to: 5)
        fake.currentOutput = FakeAudioHardware.airPodsOutput
        manager.audioHardwareChanged()
        clock.advance(to: 10)
        await waitForMoves(1)

        let line = "Audio output device switched: device 41 \"Fake Speakers\" → device 43 \"Fake AirPods\" (system default changed)"
        let deadline = Date().addingTimeInterval(5)
        while !connectionLog.store.events.contains(where: { $0.message == line }), Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(connectionLog.store.events.contains { $0.message == line && $0.category == .stream })
    }
}
