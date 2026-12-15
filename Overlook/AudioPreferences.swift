import Foundation
import Combine

/// The app's audio settings: whether the target's audio plays, whether this Mac's microphone is
/// sent, which devices each uses, and which console windows play what they receive.
///
/// One object for every console window. The settings were always app-wide in `UserDefaults`, but
/// each window's `WebRTCManager` kept a published copy of the two toggles, so switching one in one
/// window left the other windows' Settings showing, and their next connect using, the old value.
/// Every session is handed this object instead, and every window's Settings binds to it. The keys
/// are the ones these settings have always been stored under.
@MainActor
final class AudioPreferences: ObservableObject {
    /// Which console windows play the audio they receive.
    enum PlaybackScope: String, CaseIterable, Identifiable {
        /// Only the active window's: the key window, or the last one to have been key.
        case activeWindow
        case allWindows

        var id: Self { self }

        var title: String {
            switch self {
            case .activeWindow: return "Active window only"
            case .allWindows: return "All windows"
            }
        }
    }

    enum Keys {
        static let audioEnabled = "overlook.audio.enabled"
        static let micEnabled = "overlook.audio.micEnabled"
        static let inputDeviceUID = "overlook.audio.inputDeviceUID"
        static let outputDeviceUID = "overlook.audio.outputDeviceUID"
        static let playbackScope = "overlook.audio.playbackScope"
    }

    /// Takes effect on the next connect, when the audio peer connection is built; turning it off
    /// mutes playback at once.
    @Published var audioEnabled: Bool {
        didSet { defaults.set(audioEnabled, forKey: Keys.audioEnabled) }
    }
    /// Takes effect on the next connect; turning it off silences the microphone at once.
    @Published var micEnabled: Bool {
        didSet { defaults.set(micEnabled, forKey: Keys.micEnabled) }
    }
    /// The CoreAudio device UIDs to use, empty for the system default. Read when a connect builds
    /// its audio device.
    @Published var inputDeviceUID: String {
        didSet { defaults.set(inputDeviceUID, forKey: Keys.inputDeviceUID) }
    }
    @Published var outputDeviceUID: String {
        didSet { defaults.set(outputDeviceUID, forKey: Keys.outputDeviceUID) }
    }
    /// Takes effect at once, with no reconnect: a window that stops playing is muted, not
    /// disconnected (`SessionAudioRouter`).
    @Published var playbackScope: PlaybackScope {
        didSet { defaults.set(playbackScope.rawValue, forKey: Keys.playbackScope) }
    }

    /// The app's, on this Mac's own defaults (the test host's suite when hosting the tests).
    static let shared = AudioPreferences(defaults: AppEnvironment.defaults)

    /// Internal so a test can see which defaults the app's object was given.
    let defaults: UserDefaults

    /// `defaults` is `AppEnvironment.defaults` for the app's own object; tests pass a scratch suite.
    init(defaults: UserDefaults) {
        self.defaults = defaults
        audioEnabled = defaults.bool(forKey: Keys.audioEnabled)
        micEnabled = defaults.bool(forKey: Keys.micEnabled)
        inputDeviceUID = defaults.string(forKey: Keys.inputDeviceUID) ?? ""
        outputDeviceUID = defaults.string(forKey: Keys.outputDeviceUID) ?? ""
        playbackScope = PlaybackScope(rawValue: defaults.string(forKey: Keys.playbackScope) ?? "") ?? .activeWindow
    }
}

/// What one console session does with audio: whether it plays what it receives, and whether it
/// sends this Mac's microphone.
struct AudioRoute: Equatable {
    /// Plays the target's audio through this Mac's output. A session that does not still receives
    /// and decodes its audio, and still records it; only what reaches the output device is
    /// silenced (`WebRTCAudioDevice.finishPlayout`).
    var playsAudio: Bool
    /// Sends the microphone, when Microphone is on. Only the active session does: one microphone
    /// speaking into two targets at once is never what the operator meant.
    var sendsMicrophone: Bool

    /// A session the router has not reached yet behaves as one window always did.
    static let unrouted = AudioRoute(playsAudio: true, sendsMicrophone: true)

    /// The rule: a session plays if every window plays, or if it is the active session; only the
    /// active session sends the microphone.
    static func forSession(isActive: Bool, scope: AudioPreferences.PlaybackScope) -> AudioRoute {
        AudioRoute(playsAudio: scope == .allWindows || isActive, sendsMicrophone: isActive)
    }
}

/// Keeps every console session's `AudioRoute` in step with which session is active and with the
/// "Play audio from" setting. The app delegate owns one.
@MainActor
final class SessionAudioRouter {
    private var cancellable: AnyCancellable?

    init(registry: SessionRegistry, preferences: AudioPreferences) {
        // `@Published` fires in `willSet`, so the new values are the emitted ones, not what the
        // registry would report if asked back. What this holds on to is the registry's own current
        // list and active session, so it keeps no closed session alive.
        cancellable = registry.$sessions
            .combineLatest(registry.$activeSession, preferences.$playbackScope)
            .sink { sessions, active, scope in
                for session in sessions {
                    session.webRTCManager.setAudioRoute(.forSession(isActive: session === active, scope: scope))
                }
            }
    }
}

// MARK: - The toolbar's sound button

/// The volume slider's position turned into the gain applied to the output.
enum PlaybackLevel {
    /// Squared, so the slider's lower half isn't all near-silence: hearing follows loudness
    /// roughly logarithmically, and a straight line puts most of the audible change at the bottom.
    static func gain(forVolume volume: Double) -> Double {
        let clamped = min(max(volume, 0), 1)
        return clamped * clamped
    }

    /// The speaker drawn on the button: crossed out while muted, at zero, or while Audio is off.
    static func symbolName(volume: Double, isMuted: Bool, isAudioOn: Bool) -> String {
        if !isAudioOn || isMuted || volume <= 0 { return "speaker.slash" }
        return volume < 0.5 ? "speaker.wave.1" : "speaker.wave.2"
    }
}

/// Each saved KVM's volume and mute, on this Mac, in `AppEnvironment.defaults`: dictionaries
/// from the saved device's id to the volume in whole percent ("80"), and to "on" while muted.
/// A KVM with neither plays at full volume. Kept per device like the boot key, so sync between
/// Macs carries them (`SyncedSetting.perKVMKeys`).
@MainActor
final class PlaybackLevelPreferences {
    nonisolated static let volumeKey = "overlook.playback_volume.v1"
    nonisolated static let mutedKey = "overlook.playback_muted.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private func choices(_ key: String) -> [String: String] {
        (defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
    }

    func volume(deviceID: String) -> Double {
        guard let percent = choices(Self.volumeKey)[deviceID].flatMap(Int.init) else { return 1 }
        return Double(min(max(percent, 0), 100)) / 100
    }

    func isMuted(deviceID: String) -> Bool {
        choices(Self.mutedKey)[deviceID] == "on"
    }

    func setVolume(_ volume: Double, deviceID: String) {
        let percent = Int((min(max(volume, 0), 1) * 100).rounded())
        var choices = choices(Self.volumeKey)
        let value = percent == 100 ? nil : String(percent)
        guard choices[deviceID] != value else { return }
        choices[deviceID] = value
        defaults.set(choices, forKey: Self.volumeKey)
    }

    func setMuted(_ muted: Bool, deviceID: String) {
        var choices = choices(Self.mutedKey)
        let value = muted ? "on" : nil
        guard choices[deviceID] != value else { return }
        choices[deviceID] = value
        defaults.set(choices, forKey: Self.mutedKey)
    }
}

/// One window's sound button: mute and volume for the KVM it shows, remembered for that KVM
/// when it is saved (`PlaybackLevelPreferences`), for the connection only when it isn't. Every
/// change goes to `apply` (the session points it at its stream). Only the KVM's sound: the
/// microphone is Settings › Audio's.
@MainActor
final class PlaybackLevelModel: ObservableObject {
    @Published private(set) var volume: Double = 1
    @Published private(set) var isMuted = false
    /// The saved KVM whose level this is; nil while none is connected or it isn't saved.
    private(set) var deviceID: String?

    let preferences: PlaybackLevelPreferences
    var apply: ((_ muted: Bool, _ volume: Double) -> Void)? {
        didSet { push() }
    }

    init(preferences: PlaybackLevelPreferences) {
        self.preferences = preferences
    }

    private var followed: (id: String?, isSaved: Bool)?

    /// The KVM the window now shows: its remembered level, or full volume and not muted. The
    /// same KVM again (the connection republishing it) changes nothing.
    func follow(deviceID: String?, isSaved: Bool) {
        if let followed, followed.id == deviceID, followed.isSaved == isSaved { return }
        followed = (deviceID, isSaved)
        let id = isSaved ? deviceID : nil
        self.deviceID = id
        volume = id.map { preferences.volume(deviceID: $0) } ?? 1
        isMuted = id.map { preferences.isMuted(deviceID: $0) } ?? false
        push()
    }

    /// The speaker: mute, or unmute. Unmuting at zero volume brings the slider back up, so the
    /// click is heard.
    func toggleMute() {
        if isMuted || volume <= 0 {
            isMuted = false
            if volume <= 0 { volume = 0.5 }
        } else {
            isMuted = true
        }
        save()
    }

    func setMuted(_ muted: Bool) {
        guard muted != isMuted else { return }
        isMuted = muted
        save()
    }

    /// The slider. Moving it while muted unmutes, as the Mac's own volume does.
    func setVolume(_ newVolume: Double) {
        volume = min(max(newVolume, 0), 1)
        if isMuted, volume > 0 { isMuted = false }
        save()
    }

    private func save() {
        if let deviceID {
            preferences.setVolume(volume, deviceID: deviceID)
            preferences.setMuted(isMuted, deviceID: deviceID)
        }
        push()
    }

    private func push() {
        apply?(isMuted, volume)
    }
}
