import SwiftUI

// The toolbar's sound button (`PlaybackLevelModel`): the speaker mutes and unmutes this window's
// KVM sound, and the arrow beside it opens the volume slider. Two buttons, so they share one
// toolbar pill. Greyed out while disconnected or while Settings › Audio has Audio off.

/// The speaker: click to mute or unmute.
struct PlaybackMuteButton: View {
    @ObservedObject var level: PlaybackLevelModel
    @ObservedObject var audio: AudioPreferences
    let isConnected: Bool

    var body: some View {
        Button(action: { level.toggleMute() }) {
            Image(systemName: PlaybackLevel.symbolName(volume: level.volume, isMuted: level.isMuted, isAudioOn: audio.audioEnabled))
                .consoleControlIcon()
        }
        .disabled(!isConnected || !audio.audioEnabled)
        .help(PlaybackLevelText.muteHelp(isMuted: level.isMuted, volume: level.volume, isAudioOn: audio.audioEnabled))
        .accessibilityLabel(level.isMuted ? "Unmute" : "Mute")
    }
}

/// The arrow beside the speaker: opens the volume slider.
struct PlaybackVolumeButton: View {
    @ObservedObject var level: PlaybackLevelModel
    @ObservedObject var audio: AudioPreferences
    let isConnected: Bool
    /// The KVM's name, for the line under the slider.
    let deviceName: String?

    @State private var showsSlider = false

    var body: some View {
        Button(action: { showsSlider.toggle() }) {
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .frame(width: 12, height: ConsoleControlMetrics.iconSize.height)
        }
        .disabled(!isConnected || !audio.audioEnabled)
        .help("Volume")
        .accessibilityLabel("Volume")
        .popover(isPresented: $showsSlider, arrowEdge: .bottom) {
            PlaybackVolumePopover(level: level, deviceName: deviceName)
        }
    }
}

/// The slider, the percentage, Mute, and whose sound this is.
struct PlaybackVolumePopover: View {
    @ObservedObject var level: PlaybackLevelModel
    let deviceName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.1")
                    .foregroundStyle(.secondary)
                Slider(value: Binding(get: { level.volume }, set: { level.setVolume($0) }), in: 0...1)
                    .frame(width: 150)
                    .accessibilityLabel("Volume")
                Text(PlaybackLevelText.percent(level.volume))
                    .monospacedDigit()
                    .frame(width: 38, alignment: .trailing)
            }
            Toggle("Mute", isOn: Binding(get: { level.isMuted }, set: { level.setMuted($0) }))
                .toggleStyle(.checkbox)
            Text(PlaybackLevelText.scope(deviceName: deviceName, isRemembered: level.deviceID != nil))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 250)
    }
}

enum PlaybackLevelText {
    static func percent(_ volume: Double) -> String {
        "\(Int((min(max(volume, 0), 1) * 100).rounded()))%"
    }

    static func muteHelp(isMuted: Bool, volume: Double, isAudioOn: Bool) -> String {
        if !isAudioOn { return "Audio is off in Settings › Audio" }
        return isMuted || volume <= 0 ? "Unmute" : "Mute"
    }

    /// "Rack 3's sound only. Kept for this KVM." A KVM that isn't saved keeps it until the window
    /// disconnects.
    static func scope(deviceName: String?, isRemembered: Bool) -> String {
        let whose = deviceName.map { "\($0)'s sound only." } ?? "This KVM's sound only."
        return whose + (isRemembered ? " Kept for this KVM." : " Kept until you disconnect.")
    }
}
