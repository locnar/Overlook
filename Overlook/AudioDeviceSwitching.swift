import CoreAudio
import Foundation

/// When the Mac's audio devices change (AirPods connect, a default moves, a chosen device is
/// unplugged), the session moves its audio units to the new devices and nothing else: the
/// signaling socket, the video and audio peers and the HID link are never touched for it.
///
/// Three parts:
/// - `AudioOwnChangeTracker`: marks the time our own audio setup runs, so the CoreAudio events
///   that setup causes (opening a microphone can make macOS reshuffle Bluetooth devices) are not
///   taken for the operator's.
/// - `AudioDeviceChangeSettler`: waits for a burst of events to go quiet before anything acts, so
///   one AirPods connect, which raises several events, moves the units once.
/// - `AudioDeviceSwitch`: which directions are bound to a device other than the one they should
///   now use; computed by `WebRTCAudioDevice.pendingSwitch()`.

/// Thread-safe record of when our own audio units were last set up or torn down. Written on
/// libwebrtc's worker thread (`WebRTCAudioDevice`), read on the main actor (`WebRTCManager`).
final class AudioOwnChangeTracker: @unchecked Sendable {
    /// How long after our own setup ends its echoes are still ignored. 2 s: on 2026-12-07 macOS
    /// moved a default about 1.25 s after the microphone opened with AirPods as the output.
    let quietPeriod: TimeInterval
    private let now: () -> TimeInterval
    private let lock = NSLock()
    private var running = 0
    private var lastEnd: TimeInterval = -.infinity

    init(quietPeriod: TimeInterval = 2.0, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.quietPeriod = quietPeriod
        self.now = now
    }

    func begin() {
        lock.lock()
        running += 1
        lock.unlock()
    }

    func end() {
        let time = now()
        lock.lock()
        running = max(0, running - 1)
        lastEnd = time
        lock.unlock()
    }

    /// When events stop being ours: nil when they already are not, `.infinity` while a setup runs.
    func suppressedUntil() -> TimeInterval? {
        let time = now()
        lock.lock()
        defer { lock.unlock() }
        if running > 0 { return .infinity }
        let end = lastEnd + quietPeriod
        return time < end ? end : nil
    }
}

/// Collapses a burst of CoreAudio device events into one call of `onSettled`, made once no event
/// has arrived for `settleDelay`. Events while our own audio setup runs, or within the tracker's
/// quiet period after it, start nothing; if any came in, one check is made when the quiet period
/// ends, so an operator's change that happened to land then is still followed. What the check
/// does (compare bound and wanted devices) makes a re-check that finds nothing changed a no-op.
@MainActor
final class AudioDeviceChangeSettler {
    /// Schedules `fire` after `delay` seconds and returns what cancels it.
    typealias Schedule = @MainActor (_ delay: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> () -> Void

    enum EventOutcome: Equatable {
        /// The settle wait (re)started.
        case waiting
        /// Ours: our own audio setup caused it, or may have.
        case ignoredOwnChange
    }

    nonisolated static let defaultSettleDelay: TimeInterval = 0.75

    let settleDelay: TimeInterval
    private let tracker: AudioOwnChangeTracker
    private let now: () -> TimeInterval
    private let schedule: Schedule
    var onSettled: (@MainActor () -> Void)?

    private var cancelPending: (() -> Void)?
    /// When the pending call fires: the end of a settle wait, or of a quiet period that swallowed
    /// an event.
    private var pendingDeadline: TimeInterval?

    init(
        tracker: AudioOwnChangeTracker,
        settleDelay: TimeInterval = AudioDeviceChangeSettler.defaultSettleDelay,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        schedule: @escaping Schedule = AudioDeviceChangeSettler.dispatchSchedule
    ) {
        self.tracker = tracker
        self.settleDelay = settleDelay
        self.now = now
        self.schedule = schedule
    }

    /// Whether a settled call is waiting to fire.
    var isWaiting: Bool { cancelPending != nil }

    /// One CoreAudio device event.
    @discardableResult
    func noteHardwareEvent() -> EventOutcome {
        let time = now()
        if let until = tracker.suppressedUntil() {
            // Ours. Check once when the quiet period ends, unless a wait already ends later. A
            // setup still running has no end yet: the settle delay stands in, and that check asks
            // the tracker again.
            let deadline = until.isFinite ? until : time + settleDelay
            if let pendingDeadline, pendingDeadline >= deadline { return .ignoredOwnChange }
            arm(at: deadline, from: time)
            return .ignoredOwnChange
        }
        arm(at: time + settleDelay, from: time)
        return .waiting
    }

    func cancel() {
        cancelPending?()
        cancelPending = nil
        pendingDeadline = nil
    }

    private func arm(at deadline: TimeInterval, from time: TimeInterval) {
        cancel()
        pendingDeadline = deadline
        cancelPending = schedule(max(0, deadline - time)) { [weak self] in
            guard let self else { return }
            self.cancelPending = nil
            self.pendingDeadline = nil
            if let until = self.tracker.suppressedUntil() {
                // Our own setup is still running or just ended: wait it out, then check.
                let time = self.now()
                self.arm(at: until.isFinite ? until : time + self.settleDelay, from: time)
                return
            }
            self.onSettled?()
        }
    }

    /// The app's scheduler: the main queue after `delay`.
    nonisolated static func dispatchSchedule(
        _ delay: TimeInterval,
        _ fire: @escaping @MainActor () -> Void
    ) -> () -> Void {
        let item = DispatchWorkItem { MainActor.assumeIsolated { fire() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }
}

/// The directions whose audio unit is bound to a device other than the one it should use now,
/// with the device it is on and the one it should move to.
struct AudioDeviceSwitch: Equatable {
    struct Move: Equatable {
        var from: AudioDeviceID
        var to: AudioDeviceID
    }

    var output: Move?
    var input: Move?

    var isEmpty: Bool { output == nil && input == nil }
}

/// What `WebRTCAudioDevice.moveUnitsToCurrentDevices()` did: the moves it attempted, and whether
/// any of them failed to set up on its new device.
struct AudioDeviceSwitchResult: Equatable {
    var attempted = AudioDeviceSwitch()
    var failed = false
}
