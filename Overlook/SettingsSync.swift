import Foundation
import AppKit
import UniformTypeIdentifiers

// Sync between Macs (Settings › General): Overlook's setup kept the same on every Mac that turns
// it on, through one file in iCloud Drive (`~/Library/Mobile Documents/com~apple~CloudDocs/
// Overlook/Overlook Sync.json`). A file rather than iCloud key-value storage or the iCloud
// keychain, which need the iCloud capability and a team-signed build: Overlook isn't sandboxed,
// so any build can read and write the iCloud Drive folder, and iCloud carries the file between
// Macs.
//
// Each thing that syncs is a record with an id ("kvm/saved-192.168.0.131-443"), the time it last
// changed and the Mac that changed it; a deletion is a record with no value (a tombstone), kept
// for 90 days. Merging keeps the newer of each record (`SettingsSyncMerge`), so two Macs that
// changed different things both keep their changes. Overlook's stores keep no change times, so
// this Mac's records are worked out against what the last sync left (`SettingsSyncDiff`): a value
// that differs from it changed now.
//
// Never synced: tokens and passwords (the keychain), a secret snippet's text, logs, recordings,
// window and panel sizes, and the settings that belong to one Mac (audio devices, capture folders,
// the Fit this Mac entry last chosen for each KVM).

// MARK: - Records

/// What a record is: the part of its id before the first "/".
enum SyncRecordKind: String, CaseIterable {
    /// A saved KVM, by its id: its stored record (nickname, addresses, last-used address, type and
    /// capabilities).
    case kvm
    /// A certificate pin, by host:port: the fingerprint.
    case pin
    /// A snippet, by its id: the snippet as the list stores it, without a secret one's text.
    case snippet
    /// A choice kept on this Mac for one KVM, by its defaults key and the KVM's id: the boot key,
    /// and the machine Power › Wake <name> wakes.
    case kvmSetting = "kvm-setting"
    /// An address and a saved KVM the operator chose to keep separate, as `host:port|id`.
    case declinedLink = "declined-link"
    /// One of Overlook's settings on this Mac, by its defaults key.
    case setting

    func id(_ key: String) -> String {
        "\(rawValue)/\(key)"
    }

    /// The kind and key of a record id; nil for a kind this build doesn't know, which is kept in
    /// the file but never applied.
    static func parse(_ id: String) -> (kind: SyncRecordKind, key: String)? {
        guard let slash = id.firstIndex(of: "/"),
              let kind = SyncRecordKind(rawValue: String(id[..<slash])) else { return nil }
        return (kind, String(id[id.index(after: slash)...]))
    }
}

/// Milliseconds since 1970, the sync file's clock.
enum SyncClock {
    static func milliseconds(_ date: Date) -> Int {
        Int((date.timeIntervalSince1970 * 1000).rounded())
    }

    static func date(milliseconds: Int) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
}

/// One record in the sync file.
struct SyncRecord: Equatable {
    /// When it last changed, in milliseconds since 1970.
    var modified: Int
    /// The Mac that changed it (`Host.current().localizedName`), which settles two changes made in
    /// the same millisecond.
    var modifiedBy: String
    /// The value; nil for a deletion (a tombstone).
    var value: JSONValue?
    /// Fields a newer Overlook wrote that this one doesn't know, kept as they were.
    var otherFields: [String: JSONValue] = [:]

    var isDeleted: Bool { value == nil }

    private static let knownFields: Set<String> = ["modified", "modifiedBy", "value", "deleted"]

    init(modified: Int, modifiedBy: String, value: JSONValue?, otherFields: [String: JSONValue] = [:]) {
        self.modified = modified
        self.modifiedBy = modifiedBy
        self.value = value
        self.otherFields = otherFields
    }

    /// A record as the file holds it; nil when it isn't one.
    init?(json: JSONValue) {
        guard case .object(let object) = json,
              let modified = object["modified"]?.intValue,
              let modifiedBy = object["modifiedBy"]?.stringValue else { return nil }
        if object["deleted"]?.boolValue == true {
            value = nil
        } else {
            guard let stored = object["value"] else { return nil }
            value = stored.syncNormalized
        }
        self.modified = modified
        self.modifiedBy = modifiedBy
        otherFields = object.filter { !Self.knownFields.contains($0.key) }
    }

    var json: JSONValue {
        var object = otherFields
        object["modified"] = .int(modified)
        object["modifiedBy"] = .string(modifiedBy)
        if let value {
            object["value"] = value
        } else {
            object["deleted"] = .bool(true)
        }
        return .object(object)
    }
}

extension JSONValue {
    /// The value as it reads back from a file, however it was made: a whole number held as a
    /// Double becomes an Int, at any depth. A value read from this Mac's settings then compares
    /// equal to the same value read from the file.
    var syncNormalized: JSONValue {
        switch self {
        case .double(let number):
            if number.rounded() == number, abs(number) < 9_007_199_254_740_992 {
                return .int(Int(number))
            }
            return self
        case .array(let items):
            return .array(items.map(\.syncNormalized))
        case .object(let fields):
            return .object(fields.mapValues(\.syncNormalized))
        case .null, .bool, .int, .string:
            return self
        }
    }
}

// MARK: - The file

/// `Overlook Sync.json`: a format version, the Mac that last wrote it and when, and the records
/// by id. Fields this build doesn't know are kept, at the top and in each record.
struct SyncFile: Equatable {
    static let currentFormat = 1

    var format: Int
    var writtenBy: String
    var writtenAt: Date
    var records: [String: SyncRecord]
    var otherFields: [String: JSONValue] = [:]

    enum ReadError: Error, Equatable {
        /// Not JSON, or not a sync file.
        case unreadable
        /// Written by a newer Overlook, in a format this one doesn't know. Never written over.
        case newerFormat(Int)
    }

    private static let knownFields: Set<String> = ["format", "writtenBy", "writtenAt", "records"]

    static func decode(_ data: Data) throws -> SyncFile {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .object(let object) = json,
              let format = object["format"]?.intValue else {
            throw ReadError.unreadable
        }
        guard format <= currentFormat else { throw ReadError.newerFormat(format) }
        var records: [String: SyncRecord] = [:]
        if case .object(let entries)? = object["records"] {
            for (id, entry) in entries {
                if let record = SyncRecord(json: entry) {
                    records[id] = record
                }
            }
        }
        let writtenAt = object["writtenAt"]?.stringValue.flatMap { ISO8601DateFormatter().date(from: $0) }
        return SyncFile(
            format: format,
            writtenBy: object["writtenBy"]?.stringValue ?? "",
            writtenAt: writtenAt ?? Date(timeIntervalSince1970: 0),
            records: records,
            otherFields: object.filter { !knownFields.contains($0.key) }
        )
    }

    /// The file's JSON, its keys sorted, so the same records always read the same.
    func encoded() throws -> Data {
        var object = otherFields
        object["format"] = .int(format)
        object["writtenBy"] = .string(writtenBy)
        object["writtenAt"] = .string(ISO8601DateFormatter().string(from: writtenAt))
        object["records"] = .object(records.mapValues(\.json))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(JSONValue.object(object))
    }
}

// MARK: - Merging

/// Two sets of records made one. Pure, and the same whichever set comes first, so every Mac that
/// merges the same records gets the same result.
enum SettingsSyncMerge {
    /// How long a deletion is kept, so a Mac that was away for less than this still hears of it.
    static let tombstoneLifetime = 90 * 24 * 60 * 60 * 1000

    /// The newer of two versions of a record. A tie in time goes to the Mac whose name sorts
    /// last; the same time and Mac, to the version whose JSON sorts last.
    static func newer(_ a: SyncRecord, _ b: SyncRecord) -> SyncRecord {
        if a.modified != b.modified {
            return a.modified > b.modified ? a : b
        }
        if a.modifiedBy != b.modifiedBy {
            return a.modifiedBy > b.modifiedBy ? a : b
        }
        if a == b { return a }
        return sortKey(a) >= sortKey(b) ? a : b
    }

    /// Every record of both, the newer where both have one. A deletion is a record like any other,
    /// so it wins over an older version and loses to a newer one; deletions older than
    /// `tombstoneLifetime` are dropped.
    static func merge(_ ours: [String: SyncRecord], _ theirs: [String: SyncRecord], now: Int) -> [String: SyncRecord] {
        var merged = ours
        for (id, record) in theirs {
            merged[id] = merged[id].map { newer($0, record) } ?? record
        }
        return merged.filter { _, record in
            !record.isDeleted || now - record.modified < tombstoneLifetime
        }
    }

    private static func sortKey(_ record: SyncRecord) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(record.json)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

// MARK: - This Mac's records

/// What the last sync left: each record as it was merged, and this Mac's value for it as its
/// store held it afterwards. Kept in this Mac's defaults, never synced.
struct SettingsSyncState: Equatable {
    struct Entry: Equatable {
        var record: SyncRecord
        /// This Mac's value right after the sync, read back from its store; nil when it holds
        /// none (a deletion, or a record this build can't apply).
        var local: JSONValue?
    }

    var entries: [String: Entry] = [:]
    var lastSynced: Date?
    /// The other Mac that last wrote the file.
    var otherMacName: String?

    /// This Mac's values as the last sync left them.
    var locals: [String: JSONValue] {
        entries.compactMapValues(\.local)
    }

    init(entries: [String: Entry] = [:], lastSynced: Date? = nil, otherMacName: String? = nil) {
        self.entries = entries
        self.lastSynced = lastSynced
        self.otherMacName = otherMacName
    }

    /// The state stored as `data`; empty when there is none or it can't be read.
    init(data: Data?) {
        guard let data,
              case .object(let object)? = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        if case .object(let stored)? = object["entries"] {
            for (id, fields) in stored {
                guard let record = fields["record"].flatMap(SyncRecord.init(json:)) else { continue }
                entries[id] = Entry(record: record, local: fields["local"]?.syncNormalized)
            }
        }
        lastSynced = object["lastSynced"]?.intValue.map(SyncClock.date(milliseconds:))
        otherMacName = object["otherMac"]?.stringValue
    }

    var data: Data {
        var stored: [String: JSONValue] = [:]
        for (id, entry) in entries {
            var fields: [String: JSONValue] = ["record": entry.record.json]
            if let local = entry.local {
                fields["local"] = local
            }
            stored[id] = .object(fields)
        }
        var object: [String: JSONValue] = ["entries": .object(stored)]
        if let lastSynced {
            object["lastSynced"] = .int(SyncClock.milliseconds(lastSynced))
        }
        if let otherMacName {
            object["otherMac"] = .string(otherMacName)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(JSONValue.object(object))) ?? Data()
    }
}

/// This Mac's data as records, given what the last sync left. Pure.
enum SettingsSyncDiff {
    /// A value the same as the last sync left keeps its record, and its time. One that differs
    /// changed `now` on `macName`; one that has gone is a deletion made `now`. A value the last
    /// sync didn't know is new, made at `newRecordTime`: `now`, except when this Mac first joins
    /// a file that already exists (or imports one with no sync behind it), where it is 0, so that
    /// where both have a version, the file's wins.
    ///
    /// A changed value keeps the fields of the synced record that this Mac's store dropped, being
    /// fields a newer Overlook added, so an edit here doesn't lose them.
    static func localRecords(
        current: [String: JSONValue],
        state: [String: SettingsSyncState.Entry],
        now: Int,
        newRecordTime: Int,
        macName: String
    ) -> [String: SyncRecord] {
        var records: [String: SyncRecord] = [:]
        for id in Set(current.keys).union(state.keys) {
            let value = current[id]
            guard let entry = state[id] else {
                if let value {
                    records[id] = SyncRecord(modified: newRecordTime, modifiedBy: macName, value: value)
                }
                continue
            }
            if value == entry.local {
                records[id] = entry.record
                continue
            }
            guard let value else {
                records[id] = entry.record.isDeleted
                    ? entry.record
                    : SyncRecord(modified: now, modifiedBy: macName, value: nil)
                continue
            }
            let carried = carryingUnknownFields(value, record: entry.record.value, local: entry.local)
            if carried == entry.record.value {
                records[id] = entry.record
            } else {
                records[id] = SyncRecord(modified: now, modifiedBy: macName, value: carried, otherFields: entry.record.otherFields)
            }
        }
        return records
    }

    /// `value` with the fields `record` has and `local` (the same record as this Mac's store
    /// read it back) lacks, unless `value` has them itself.
    static func carryingUnknownFields(_ value: JSONValue, record: JSONValue?, local: JSONValue?) -> JSONValue {
        guard case .object(var object) = value,
              case .object(let synced)? = record,
              case .object(let applied)? = local else { return value }
        for (key, field) in synced where applied[key] == nil && object[key] == nil {
            object[key] = field
        }
        return .object(object)
    }
}

// MARK: - Where the data lives on this Mac

/// One of Overlook's settings on this Mac that syncs: its defaults key and the type stored there.
struct SyncedSetting {
    enum ValueType {
        case bool
        case double
        case string
    }

    let key: String
    let type: ValueType
    /// Sets an applied value on the object that holds the setting in memory, so the windows show
    /// it at once. Nil for a setting read from the defaults where it's used (`@AppStorage`).
    let didApply: (@MainActor (JSONValue) -> Void)?

    init(key: String, type: ValueType, didApply: (@MainActor (JSONValue) -> Void)? = nil) {
        self.key = key
        self.type = type
        self.didApply = didApply
    }

    func read(from defaults: UserDefaults) -> JSONValue? {
        guard let object = defaults.object(forKey: key) else { return nil }
        switch type {
        case .bool: return (object as? Bool).map(JSONValue.bool)
        case .double: return (object as? Double).map { JSONValue.double($0).syncNormalized }
        case .string: return (object as? String).map(JSONValue.string)
        }
    }

    /// Stores `value` when it is of this setting's type and differs from what is stored.
    @MainActor
    func apply(_ value: JSONValue, to defaults: UserDefaults) {
        guard value != read(from: defaults) else { return }
        switch type {
        case .bool:
            guard let on = value.boolValue else { return }
            defaults.set(on, forKey: key)
        case .double:
            guard let number = value.doubleValue else { return }
            defaults.set(number, forKey: key)
        case .string:
            guard let text = value.stringValue else { return }
            defaults.set(text, forKey: key)
        }
        didApply?(value)
    }

    /// The per-KVM choices kept on this Mac that sync: dictionaries from a saved KVM's id to the
    /// choice. Fit this Mac's last entry (`FitThisMacModel.lastEntriesKey`) is left out: it
    /// decides whether this Mac offers to refit the KVM's EDID to its own screen.
    static let perKVMKeys = [
        BootKeyPreferences.defaultsKey, WakeTargetPreferences.defaultsKey, SlowTypingPreferences.defaultsKey,
        CommandTapPreferences.defaultsKey, PlaybackLevelPreferences.volumeKey, PlaybackLevelPreferences.mutedKey,
    ]

    /// Overlook's settings on this Mac that sync. Not synced: the audio devices and capture
    /// folders (this Mac's own), window and panel sizes, the log panel's level, and verbose
    /// logging.
    @MainActor
    static func macSettings(defaults: UserDefaults) -> [SyncedSetting] {
        // The app's settings objects hold their values in memory, so an applied value is set on
        // them too. A test's scratch suite has none to tell.
        let isApp = defaults === AppEnvironment.defaults
        let input: InputPreferences? = isApp ? .shared : nil
        let capture: CapturePreferences? = isApp ? .shared : nil
        let connection: ConnectionPreferences? = isApp ? .shared : nil
        let audio: AudioPreferences? = isApp ? .shared : nil
        let network: NetworkPreferences? = isApp ? .shared : nil
        let notifications: NotificationPreferences? = isApp ? .shared : nil
        let notificationSettings = [
            SyncedSetting(key: NotificationPreferences.Keys.enabled, type: .bool) { value in
                guard let on = value.boolValue else { return }
                notifications?.isEnabled = on
            },
        ] + NotificationKind.allCases.map { kind in
            SyncedSetting(key: kind.defaultsKey, type: .bool) { value in
                guard let on = value.boolValue else { return }
                notifications?.set(kind, isOn: on)
            }
        }
        return notificationSettings + [
            SyncedSetting(key: AppAppearance.key, type: .string) { value in
                // Open windows follow the stored value; this covers having none open.
                guard isApp, let stored = value.stringValue else { return }
                AppAppearance.apply(stored)
            },
            SyncedSetting(key: ConnectionPreferences.Keys.wakeDisplayOnConnect, type: .bool) { value in
                guard let on = value.boolValue else { return }
                connection?.wakeDisplayOnConnect = on
            },
            SyncedSetting(key: InputPreferences.Keys.relativeSensitivity, type: .double) { value in
                guard let number = value.doubleValue else { return }
                input?.relativeSensitivity = number
            },
            SyncedSetting(key: InputPreferences.Keys.unacceleratedInput, type: .bool) { value in
                guard let on = value.boolValue else { return }
                input?.useUnacceleratedRelativeInput = on
            },
            SyncedSetting(key: InputPreferences.Keys.trackpadScrollSpeed, type: .double) { value in
                guard let number = value.doubleValue else { return }
                input?.trackpadScrollSpeed = number
            },
            SyncedSetting(key: InputPreferences.Keys.sendsSystemShortcuts, type: .bool) { value in
                guard let on = value.boolValue else { return }
                input?.sendsSystemShortcuts = on
            },
            SyncedSetting(key: CapturePreferences.Keys.recordingMode, type: .string) { value in
                guard let mode = value.stringValue.flatMap(RecordingMode.init(rawValue:)) else { return }
                capture?.recordingMode = mode
            },
            SyncedSetting(key: CapturePreferences.Keys.videoCodec, type: .string) { value in
                guard let codec = value.stringValue.flatMap(RecordingVideoCodec.init(rawValue:)) else { return }
                capture?.videoCodec = codec
            },
            SyncedSetting(key: CapturePreferences.Keys.showsRegionOutline, type: .bool) { value in
                guard let on = value.boolValue else { return }
                capture?.showsRegionOutline = on
            },
            SyncedSetting(key: AudioPreferences.Keys.audioEnabled, type: .bool) { value in
                guard let on = value.boolValue else { return }
                audio?.audioEnabled = on
            },
            SyncedSetting(key: AudioPreferences.Keys.micEnabled, type: .bool) { value in
                guard let on = value.boolValue else { return }
                audio?.micEnabled = on
            },
            SyncedSetting(key: AudioPreferences.Keys.playbackScope, type: .string) { value in
                guard let scope = value.stringValue.flatMap(AudioPreferences.PlaybackScope.init(rawValue:)) else { return }
                audio?.playbackScope = scope
            },
            SyncedSetting(key: NetworkPreferences.Keys.mediaAddresses, type: .string) { value in
                guard let addresses = value.stringValue.flatMap(MediaAddresses.init(rawValue:)) else { return }
                network?.mediaAddresses = addresses
            },
            SyncedSetting(key: StreamStatsOverlay.showStatsKey, type: .bool),
            SyncedSetting(key: FitThisMacModel.modeKey, type: .string),
            // Search for KVM's places to look (`VideoSurfaceView`).
            SyncedSetting(key: "overlook.kvmSearch.otherAddresses", type: .bool),
            SyncedSetting(key: "overlook.kvmSearch.macNetworks", type: .bool),
            SyncedSetting(key: "overlook.kvmSearch.aroundLastAddress", type: .bool),
            SyncedSetting(key: KVMEjectReminder.skipKey, type: .bool),
        ]
    }
}

/// Reads this Mac's data that syncs as values by record id, and applies merged records to the
/// stores that hold it.
@MainActor
final class SettingsSyncSources {
    let defaults: UserDefaults
    let catalog: KVMDeviceManager
    let trustStore: DeviceTrustStore
    let snippets: SnippetPreferences
    let settings: [SyncedSetting]

    init(
        defaults: UserDefaults,
        catalog: KVMDeviceManager,
        trustStore: DeviceTrustStore,
        snippets: SnippetPreferences,
        settings: [SyncedSetting]? = nil
    ) {
        self.defaults = defaults
        self.catalog = catalog
        self.trustStore = trustStore
        self.snippets = snippets
        self.settings = settings ?? SyncedSetting.macSettings(defaults: defaults)
    }

    func currentValues() -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for (id, value) in catalog.syncedDeviceRecords() {
            values[SyncRecordKind.kvm.id(id)] = value
        }
        for (key, fingerprint) in trustStore.allPins() {
            values[SyncRecordKind.pin.id(key)] = .string(fingerprint)
        }
        for snippet in snippets.syncedSnippetRecords() {
            values[SyncRecordKind.snippet.id(snippet.id)] = snippet.value
        }
        for key in SyncedSetting.perKVMKeys {
            for (deviceID, choice) in perKVMChoices(key) {
                values[SyncRecordKind.kvmSetting.id("\(key)/\(deviceID)")] = .string(choice)
            }
        }
        for pair in defaults.stringArray(forKey: KVMDeviceManager.declinedLinksKey) ?? [] {
            values[SyncRecordKind.declinedLink.id(pair)] = .bool(true)
        }
        for setting in settings {
            if let value = setting.read(from: defaults) {
                values[SyncRecordKind.setting.id(setting.key)] = value
            }
        }
        return values
    }

    /// Makes this Mac's data what `records` say: each value stored, each deletion carried out,
    /// and anything `records` doesn't mention left as it is. Returns the ids whose value here
    /// changed. A setting is never deleted; a record of a kind this build doesn't know is skipped.
    @discardableResult
    func apply(_ records: [String: SyncRecord]) -> Set<String> {
        let before = currentValues()
        var upserts: [SyncRecordKind: [String: JSONValue]] = [:]
        var removals: [SyncRecordKind: Set<String>] = [:]
        for (id, record) in records {
            guard let parsed = SyncRecordKind.parse(id) else { continue }
            if let value = record.value {
                upserts[parsed.kind, default: [:]][parsed.key] = value
            } else {
                removals[parsed.kind, default: []].insert(parsed.key)
            }
        }

        catalog.applySyncedDeviceRecords(upserts[.kvm] ?? [:], removing: removals[.kvm] ?? [])

        // After the KVMs, so a pin goes only once no saved KVM here uses its address.
        let addressesInUse = Set(catalog.availableDevices.filter(\.isSaved).flatMap(\.addresses).map {
            DeviceTrustStore.key(host: $0.host, port: $0.port)
        })
        trustStore.applySyncedPins(
            set: (upserts[.pin] ?? [:]).compactMapValues(\.stringValue),
            remove: removals[.pin] ?? [],
            inUse: addressesInUse
        )

        // The snippets in the order their records give: two that claim the same place (added
        // on two Macs) go in the order they changed, then by id.
        let snippetValues = upserts[.snippet] ?? [:]
        let snippetOrder = snippetValues.keys.sorted { a, b in
            let aPosition = snippetValues[a]?[SnippetPreferences.syncPositionField]?.intValue ?? Int.max
            let bPosition = snippetValues[b]?[SnippetPreferences.syncPositionField]?.intValue ?? Int.max
            if aPosition != bPosition { return aPosition < bPosition }
            let aTime = records[SyncRecordKind.snippet.id(a)]?.modified ?? 0
            let bTime = records[SyncRecordKind.snippet.id(b)]?.modified ?? 0
            return aTime != bTime ? aTime < bTime : a < b
        }
        snippets.applySyncedSnippetRecords(
            snippetOrder.compactMap { id in snippetValues[id].map { (id: id, value: $0) } },
            removing: removals[.snippet] ?? []
        )

        for key in SyncedSetting.perKVMKeys {
            let prefix = key + "/"
            let stored = perKVMChoices(key)
            var choices = stored
            for (recordKey, value) in upserts[.kvmSetting] ?? [:] where recordKey.hasPrefix(prefix) {
                if let choice = value.stringValue {
                    choices[String(recordKey.dropFirst(prefix.count))] = choice
                }
            }
            for recordKey in removals[.kvmSetting] ?? [] where recordKey.hasPrefix(prefix) {
                choices.removeValue(forKey: String(recordKey.dropFirst(prefix.count)))
            }
            if choices != stored {
                defaults.set(choices, forKey: key)
            }
        }

        let declined = defaults.stringArray(forKey: KVMDeviceManager.declinedLinksKey) ?? []
        let undeclined = removals[.declinedLink] ?? []
        var updatedDeclined = declined.filter { !undeclined.contains($0) }
        for pair in (upserts[.declinedLink] ?? [:]).keys.sorted() where !updatedDeclined.contains(pair) {
            updatedDeclined.append(pair)
        }
        if updatedDeclined != declined {
            defaults.set(updatedDeclined, forKey: KVMDeviceManager.declinedLinksKey)
        }

        let settingValues = upserts[.setting] ?? [:]
        for setting in settings {
            if let value = settingValues[setting.key] {
                setting.apply(value, to: defaults)
            }
        }

        let after = currentValues()
        return Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
    }

    private func perKVMChoices(_ key: String) -> [String: String] {
        (defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
    }
}

// MARK: - The file in iCloud Drive

/// Where the sync file lives, and reading and writing it with file coordination, so iCloud never
/// sees half a file. Not tied to the main actor: the file is read and written off it, as a read
/// can wait for iCloud to download the file.
struct SettingsSyncLocation: Sendable {
    static let fileName = "Overlook Sync.json"

    /// iCloud Drive's own folder, which exists only when iCloud Drive is on for this Mac.
    let cloudDocs: URL

    var folder: URL { cloudDocs.appendingPathComponent("Overlook", isDirectory: true) }
    var file: URL { folder.appendingPathComponent(Self.fileName, isDirectory: false) }

    /// `~/Library/Mobile Documents/com~apple~CloudDocs`. Overlook isn't sandboxed, so this is the
    /// user's own home.
    static var iCloudDrive: SettingsSyncLocation {
        SettingsSyncLocation(cloudDocs: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true))
    }

    /// Whether iCloud Drive is on for this Mac.
    var isAvailable: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: cloudDocs.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    func modificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    /// The file's contents; nil when there is no file yet. `presenter` is the caller's own, which
    /// is then not told of this access.
    func read(presenter: NSFilePresenter?) throws -> Data? {
        var coordinationError: NSError?
        var result: Result<Data?, Error> = .success(nil)
        NSFileCoordinator(filePresenter: presenter).coordinate(readingItemAt: file, options: [], error: &coordinationError) { url in
            result = Result {
                FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    /// Reads the file and writes what `update` makes of it (nothing when it returns nil), with no
    /// other coordinated access in between. Makes the folder first.
    func update(presenter: NSFilePresenter?, _ update: (Data?) throws -> Data?) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var coordinationError: NSError?
        var failure: Error?
        NSFileCoordinator(filePresenter: presenter).coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { url in
            do {
                let existing = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
                guard let data = try update(existing) else { return }
                try Self.writeAtomically(data, to: url)
            } catch {
                failure = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let failure { throw failure }
    }

    /// Writes to a file of its own in the same folder, then puts it in place of `url`, so the
    /// file is never seen half written.
    static func writeAtomically(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp", isDirectory: false)
        try data.write(to: temporary)
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    /// What to write over the file holding `existing`: `records` merged with the records it
    /// holds now, which another Mac may have changed since it was last read. Nil data when the
    /// file already holds exactly that. Throws for a file of a newer format, which is never
    /// written over, and for one that isn't a sync file.
    static func merged(
        _ records: [String: SyncRecord],
        into existing: Data?,
        writtenBy: String,
        at now: Int
    ) throws -> (data: Data?, records: [String: SyncRecord]) {
        let current = try existing.map(SyncFile.decode)
        let merged = SettingsSyncMerge.merge(records, current?.records ?? [:], now: now)
        if let current, merged == current.records {
            return (nil, merged)
        }
        let file = SyncFile(
            format: SyncFile.currentFormat,
            writtenBy: writtenBy,
            writtenAt: SyncClock.date(milliseconds: now),
            records: merged,
            otherFields: current?.otherFields ?? [:]
        )
        return (try file.encoded(), merged)
    }
}

/// Hears of the sync file changing: iCloud bringing down another Mac's version, which replaces
/// the file rather than writing into it.
final class SettingsSyncFilePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    private let onChange: @Sendable () -> Void

    init(url: URL, onChange: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        presentedItemOperationQueue = OperationQueue()
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
        self.onChange = onChange
        super.init()
    }

    func presentedItemDidChange() {
        onChange()
    }

    func presentedItemDidGain(_ version: NSFileVersion) {
        onChange()
    }
}

// MARK: - Syncing

/// Settings › General › Sync between Macs: the switch, and the syncs it runs. A sync reads the
/// file, merges it with this Mac's records, applies the result here and writes it back when the
/// file lacks any of it. Syncs run when the switch is turned on, at launch, when Overlook becomes
/// the active app, a few seconds after this Mac's synced data changes, and when the file changes
/// (heard from the file presenter, or seen by a check every 60 seconds, as iCloud may replace the
/// file without telling the presenter). Applying another Mac's changes leaves this Mac's records
/// as they were merged, so it never writes the file again by itself.
@MainActor
final class SettingsSync: ObservableObject {
    enum Keys {
        static let enabled = "overlook.sync.enabled"
        /// What the last sync left (`SettingsSyncState`). Never synced.
        static let state = "overlook.sync.state.v1"
    }

    /// How long after a change to synced data the sync waits, so a burst of changes (a slider, a
    /// snippet being typed) is one sync.
    static let localChangeDelay: Duration = .seconds(3)
    /// How often the file's modification date is checked.
    static let checkInterval: TimeInterval = 60

    @Published private(set) var isEnabled: Bool
    @Published private(set) var isICloudDriveAvailable: Bool
    @Published private(set) var lastSynced: Date?
    @Published private(set) var otherMacName: String?
    /// The last sync's, export's or import's error, shown in red under the group.
    @Published private(set) var errorMessage: String?
    /// "Imported 2 KVMs and 3 snippets.", after an import.
    @Published private(set) var importMessage: String?

    /// The red line under the group: the last error, or why the switch can't be turned on.
    var displayedError: String? {
        if let errorMessage { return errorMessage }
        return !isEnabled && !isICloudDriveAvailable ? SettingsSyncText.iCloudDriveOff : nil
    }

    let defaults: UserDefaults
    let sources: SettingsSyncSources
    let location: SettingsSyncLocation
    /// Whether this object syncs by itself (the app's), or only when told (a test's).
    private let automatic: Bool
    private let now: () -> Date
    private var state: SettingsSyncState
    private var macName: String?
    private var isSyncing = false
    private var syncAgain = false
    private var localChangeCheck: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var checkTimer: Timer?
    private var presenter: SettingsSyncFilePresenter?
    private var lastSeenFileDate: Date?

    /// `macName` and `now` are for tests; the app's Mac name is `Host.current().localizedName`.
    init(
        defaults: UserDefaults,
        sources: SettingsSyncSources,
        location: SettingsSyncLocation = .iCloudDrive,
        macName: String? = nil,
        automatic: Bool = true,
        now: @escaping () -> Date = Date.init
    ) {
        self.defaults = defaults
        self.sources = sources
        self.location = location
        self.macName = macName
        self.automatic = automatic
        self.now = now
        let stored = SettingsSyncState(data: defaults.data(forKey: Keys.state))
        state = stored
        isEnabled = defaults.bool(forKey: Keys.enabled)
        isICloudDriveAvailable = location.isAvailable
        lastSynced = stored.lastSynced
        otherMacName = stored.otherMacName
    }

    deinit {
        checkTimer?.invalidate()
        localChangeCheck?.cancel()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        if let presenter {
            NSFileCoordinator.removeFilePresenter(presenter)
        }
    }

    /// At launch: syncs, and keeps syncing, if the switch is on.
    func start() {
        isICloudDriveAvailable = location.isAvailable
        guard isEnabled else { return }
        startWatching()
        syncSoon()
    }

    /// Looks again for iCloud Drive, as the Settings window opens.
    func refreshAvailability() {
        isICloudDriveAvailable = location.isAvailable
    }

    /// The switch. It can't be turned on without iCloud Drive.
    func setEnabled(_ on: Bool) {
        if on {
            isICloudDriveAvailable = location.isAvailable
            guard isICloudDriveAvailable else {
                errorMessage = SettingsSyncText.iCloudDriveOff
                return
            }
            errorMessage = nil
            isEnabled = true
            defaults.set(true, forKey: Keys.enabled)
            startWatching()
            if automatic {
                syncSoon()
            }
        } else {
            isEnabled = false
            defaults.set(false, forKey: Keys.enabled)
            stopWatching()
            errorMessage = nil
        }
    }

    private func syncSoon() {
        Task { await sync() }
    }

    /// One sync. One that is asked for while another runs follows it.
    func sync() async {
        guard isEnabled else { return }
        guard !isSyncing else {
            syncAgain = true
            return
        }
        isSyncing = true
        await runSync()
        isSyncing = false
        if syncAgain {
            syncAgain = false
            syncSoon()
        }
    }

    private func runSync() async {
        isICloudDriveAvailable = location.isAvailable
        guard isICloudDriveAvailable else {
            errorMessage = SettingsSyncText.iCloudDriveOff
            return
        }
        let name = await resolvedMacName()
        let location = self.location
        let presenter = self.presenter
        let read = await Task.detached { Result { try location.read(presenter: presenter) } }.value

        let remote: SyncFile?
        do {
            remote = try read.get().map(SyncFile.decode)
        } catch {
            errorMessage = Self.message(for: error)
            return
        }
        lastSeenFileDate = location.modificationDate()

        let nowMilliseconds = SyncClock.milliseconds(now())
        let local = SettingsSyncDiff.localRecords(
            current: sources.currentValues(),
            state: state.entries,
            now: nowMilliseconds,
            newRecordTime: state.entries.isEmpty && remote != nil ? 0 : nowMilliseconds,
            macName: name
        )
        let merged = SettingsSyncMerge.merge(local, remote?.records ?? [:], now: nowMilliseconds)
        if let writer = remote?.writtenBy, !writer.isEmpty, writer != name {
            state.otherMacName = writer
        }
        adopt(merged)

        if merged != remote?.records {
            let outcome = await Task.detached { () -> Result<[String: SyncRecord], Error> in
                Result {
                    var written = merged
                    try location.update(presenter: presenter) { existing in
                        let result = try SettingsSyncLocation.merged(merged, into: existing, writtenBy: name, at: nowMilliseconds)
                        written = result.records
                        return result.data
                    }
                    return written
                }
            }.value
            switch outcome {
            case .success(let written):
                lastSeenFileDate = location.modificationDate()
                // Another Mac wrote between the read and the write: its changes are in the file
                // now, and are applied here by the next sync.
                if written != merged {
                    syncAgain = true
                }
            case .failure(let error):
                errorMessage = Self.message(for: error)
                saveState()
                return
            }
        }

        state.lastSynced = now()
        saveState()
        lastSynced = state.lastSynced
        otherMacName = state.otherMacName
        errorMessage = nil
    }

    /// Applies `merged` here and remembers it, with this Mac's values as its stores read them
    /// back. Returns the ids whose value here changed.
    @discardableResult
    private func adopt(_ merged: [String: SyncRecord]) -> Set<String> {
        let changed = sources.apply(merged)
        let after = sources.currentValues()
        var entries: [String: SettingsSyncState.Entry] = [:]
        for (id, record) in merged {
            entries[id] = SettingsSyncState.Entry(record: record, local: after[id])
        }
        state.entries = entries
        saveState()
        return changed
    }

    private func saveState() {
        let data = state.data
        guard defaults.data(forKey: Keys.state) != data else { return }
        defaults.set(data, forKey: Keys.state)
    }

    private func resolvedMacName() async -> String {
        if let macName { return macName }
        // `Host` can take a moment to answer, so it is asked off the main thread, once.
        let found = await Task.detached { Host.current().localizedName ?? "" }.value
        let name = found.isEmpty ? "Mac" : found
        macName = name
        return name
    }

    static func message(for error: Error, importing: Bool = false) -> String {
        if let readError = error as? SyncFile.ReadError {
            switch readError {
            case .newerFormat:
                return SettingsSyncText.newerFormat
            case .unreadable:
                return importing ? "That file isn't an Overlook settings file." : "The sync file in iCloud Drive isn't one Overlook can read."
            }
        }
        return importing ? "Couldn't import: \(error.localizedDescription)" : "Couldn't sync: \(error.localizedDescription)"
    }

    // MARK: Watching

    private func startWatching() {
        guard automatic, observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSoon() }
        })
        // Every store that syncs keeps its data in these defaults, so any change to synced data
        // is heard here. Most changes are to something else (a window's frame), and applying a
        // sync's own changes is one too: the check compares the synced values with what the last
        // sync left, and syncs only when they differ.
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteLocalChange() }
        })
        let presenter = SettingsSyncFilePresenter(url: location.file) { [weak self] in
            Task { @MainActor in self?.syncSoon() }
        }
        NSFileCoordinator.addFilePresenter(presenter)
        self.presenter = presenter
        let timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFile() }
        }
        timer.tolerance = 10
        checkTimer = timer
    }

    private func stopWatching() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        if let presenter {
            NSFileCoordinator.removeFilePresenter(presenter)
        }
        presenter = nil
        checkTimer?.invalidate()
        checkTimer = nil
        localChangeCheck?.cancel()
        localChangeCheck = nil
    }

    private func noteLocalChange() {
        localChangeCheck?.cancel()
        localChangeCheck = Task { [weak self] in
            try? await Task.sleep(for: Self.localChangeDelay)
            guard !Task.isCancelled, let self, self.isEnabled else { return }
            if self.sources.currentValues() != self.state.locals {
                await self.sync()
            }
        }
    }

    private func checkFile() {
        guard isEnabled else { return }
        if location.modificationDate() != lastSeenFileDate {
            syncSoon()
        }
    }

    // MARK: Export and import

    /// The sync file's JSON for this Mac's data as it is now, without deletions.
    func exportData() async throws -> Data {
        let name = await resolvedMacName()
        let date = now()
        let nowMilliseconds = SyncClock.milliseconds(date)
        let local = SettingsSyncDiff.localRecords(
            current: sources.currentValues(),
            state: state.entries,
            now: nowMilliseconds,
            newRecordTime: nowMilliseconds,
            macName: name
        )
        let file = SyncFile(
            format: SyncFile.currentFormat,
            writtenBy: name,
            writtenAt: date,
            records: local.filter { !$0.value.isDeleted }
        )
        return try file.encoded()
    }

    struct ImportResult: Equatable {
        var kvms: Int
        var snippets: Int
    }

    /// Merges an exported or sync file with this Mac's data as a sync does, and applies the
    /// result here. Counts the KVMs and snippets added or changed. With the switch on, the next
    /// sync takes them to the other Macs.
    func importData(_ data: Data) async throws -> ImportResult {
        let file = try SyncFile.decode(data)
        let name = await resolvedMacName()
        let nowMilliseconds = SyncClock.milliseconds(now())
        let local = SettingsSyncDiff.localRecords(
            current: sources.currentValues(),
            state: state.entries,
            now: nowMilliseconds,
            newRecordTime: state.entries.isEmpty ? 0 : nowMilliseconds,
            macName: name
        )
        let merged = SettingsSyncMerge.merge(local, file.records, now: nowMilliseconds)
        let changed = adopt(merged)
        let after = sources.currentValues()
        func count(_ kind: SyncRecordKind) -> Int {
            changed.filter { id in SyncRecordKind.parse(id)?.kind == kind && after[id] != nil }.count
        }
        if automatic, isEnabled {
            syncSoon()
        }
        return ImportResult(kvms: count(.kvm), snippets: count(.snippet))
    }

    /// Export…: a save panel, then the file. App-modal, like the capture folders' panel.
    func chooseExportFile() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = SettingsSyncLocation.fileName
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.message = "Export Overlook's saved KVMs, snippets and settings."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importMessage = nil
        Task {
            do {
                let data = try await exportData()
                try data.write(to: url, options: .atomic)
                errorMessage = nil
            } catch {
                errorMessage = "Couldn't export: \(error.localizedDescription)"
            }
        }
    }

    /// Import…: an open panel, then the merge.
    func chooseImportFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose an Overlook settings file to import."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let result = try await importData(try Data(contentsOf: url))
                importMessage = SettingsSyncText.imported(kvms: result.kvms, snippets: result.snippets)
                errorMessage = nil
            } catch {
                importMessage = nil
                errorMessage = Self.message(for: error, importing: true)
            }
        }
    }
}

// MARK: - Words

enum SettingsSyncText {
    static let header = "Sync between Macs"
    static let toggle = "Sync through iCloud Drive"
    static let whatSyncs = "Saved KVMs and their addresses, certificate pins, snippets, each KVM's boot key and wake machine, and Overlook's settings."
    static let keychainCaption = "Passwords and secret snippets stay in this Mac's Keychain: sign in to each KVM once per Mac."
    static let iCloudDriveOff = "iCloud Drive isn't turned on for this Mac."
    static let newerFormat = "This file was written by a newer Overlook."
    static let notSynced = "Not synced yet"

    /// "Last synced: just now · with "MacBook Pro"", or "Not synced yet".
    static func lastSynced(_ date: Date?, with otherMac: String?, now: Date) -> String {
        guard let date else { return notSynced }
        let when: String
        if now.timeIntervalSince(date) < 60 {
            when = "just now"
        } else {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            when = formatter.localizedString(for: date, relativeTo: now)
        }
        guard let otherMac, !otherMac.isEmpty else { return "Last synced: \(when)" }
        return "Last synced: \(when) · with \"\(otherMac)\""
    }

    static func imported(kvms: Int, snippets: Int) -> String {
        "Imported \(kvms) \(kvms == 1 ? "KVM" : "KVMs") and \(snippets) \(snippets == 1 ? "snippet" : "snippets")."
    }
}
