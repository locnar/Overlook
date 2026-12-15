import Foundation
import Testing
@testable import Overlook

// MARK: - Fixtures

/// A stand-in for iCloud Drive's folder, in the temporary folder, removed when the test lets go
/// of it. With `exists` false, iCloud Drive is off.
final class SyncTestDrive {
    let root: URL

    init(exists: Bool = true) {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OverlookSyncTests-\(UUID().uuidString)", isDirectory: true)
        if exists {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    var location: SettingsSyncLocation { SettingsSyncLocation(cloudDocs: root) }

    var data: Data? { try? Data(contentsOf: location.file) }

    var text: String { data.map { String(decoding: $0, as: UTF8.self) } ?? "" }

    func file() throws -> SyncFile {
        try SyncFile.decode(try Data(contentsOf: location.file))
    }

    func write(_ file: SyncFile) throws {
        try FileManager.default.createDirectory(at: location.folder, withIntermediateDirectories: true)
        try file.encoded().write(to: location.file)
    }
}

/// The time every Mac in a test reads, moved on by hand.
final class SyncTestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)

    func advance(_ seconds: TimeInterval = 10) {
        now += seconds
    }
}

/// One Mac: its stores, each on a scratch suite of its own with an in-memory keychain, and its
/// sync, on the shared drive, with the switch on. It syncs only when a test says so.
@MainActor
final class SyncTestMac {
    static let lan = DeviceAddress(host: "192.168.0.131", port: 443)
    static let tailnet = DeviceAddress(host: "mdesktopkvm", port: 443)

    let scratch: ScratchDefaults
    let credentials: FakeCredentialStore
    let secrets: InMemorySnippetSecrets
    let trust: DeviceTrustStore
    let catalog: KVMDeviceManager
    let snippets: SnippetPreferences
    let sync: SettingsSync

    var defaults: UserDefaults { scratch.defaults }

    init(_ name: String, drive: SyncTestDrive, clock: SyncTestClock) {
        let scratch = ScratchDefaults()
        let credentials = FakeCredentialStore()
        let secrets = InMemorySnippetSecrets()
        let trust = DeviceTrustStore(defaults: scratch.defaults)
        let catalog = Fixtures.catalog(scratch, credentials: credentials, trust: trust)
        let snippets = SnippetPreferences(defaults: scratch.defaults, secrets: secrets)
        self.scratch = scratch
        self.credentials = credentials
        self.secrets = secrets
        self.trust = trust
        self.catalog = catalog
        self.snippets = snippets
        let sources = SettingsSyncSources(defaults: scratch.defaults, catalog: catalog, trustStore: trust, snippets: snippets)
        sync = SettingsSync(
            defaults: scratch.defaults,
            sources: sources,
            location: drive.location,
            macName: name,
            automatic: false,
            now: { clock.now }
        )
        sync.setEnabled(true)
    }

    /// The Desk KVM, saved through its LAN address with a token.
    @discardableResult
    func saveDesk(addresses: [DeviceAddress] = [SyncTestMac.lan]) -> KVMDevice {
        let saved = catalog.persistDevice(Fixtures.device(nickname: "Desk", host: Self.lan.host, authToken: "token-a"))
        return catalog.saveEdits(of: saved, nickname: "Desk", addresses: addresses)!
    }

    var savedDevices: [KVMDevice] {
        catalog.availableDevices.filter(\.isSaved)
    }

    @discardableResult
    func addSnippet(_ name: String, text: String, secret: Bool = false) -> Snippet {
        var snippet = snippets.add()
        snippet.name = name
        snippet.text = text
        snippet.isSecret = secret
        snippets.update(snippet)
        return snippet
    }
}

private func record(_ modified: Int, _ mac: String, _ value: JSONValue?) -> SyncRecord {
    SyncRecord(modified: modified, modifiedBy: mac, value: value)
}

// MARK: - Merging

@Suite("Sync between Macs: merging")
struct SettingsSyncMergeTests {
    @Test func twoMacsEditingDifferentRecordsBothKeepTheirChanges() {
        let ours = ["kvm/desk": record(100, "Mac A", .string("Desk")), "snippet/one": record(50, "Mac A", .string("ls"))]
        let theirs = ["kvm/rack": record(200, "Mac B", .string("Rack")), "snippet/one": record(50, "Mac A", .string("ls"))]

        let merged = SettingsSyncMerge.merge(ours, theirs, now: 300)

        #expect(merged == [
            "kvm/desk": record(100, "Mac A", .string("Desk")),
            "kvm/rack": record(200, "Mac B", .string("Rack")),
            "snippet/one": record(50, "Mac A", .string("ls")),
        ])
    }

    @Test func theNewerEditOfTheSameRecordWins() {
        let older = ["kvm/desk": record(100, "Mac A", .string("Desk"))]
        let newer = ["kvm/desk": record(101, "Mac B", .string("Office"))]

        #expect(SettingsSyncMerge.merge(older, newer, now: 200)["kvm/desk"]?.value == .string("Office"))
        #expect(SettingsSyncMerge.merge(newer, older, now: 200)["kvm/desk"]?.value == .string("Office"))
    }

    @Test func aDeletionNewerThanAnEditDeletes() {
        let edit = ["kvm/desk": record(100, "Mac A", .string("Desk"))]
        let deletion = ["kvm/desk": record(150, "Mac B", nil)]

        let merged = SettingsSyncMerge.merge(edit, deletion, now: 200)

        #expect(merged["kvm/desk"]?.isDeleted == true)
        #expect(merged["kvm/desk"]?.modifiedBy == "Mac B")
    }

    @Test func anEditNewerThanADeletionKeepsTheRecord() {
        let deletion = ["kvm/desk": record(100, "Mac B", nil)]
        let edit = ["kvm/desk": record(150, "Mac A", .string("Desk"))]

        #expect(SettingsSyncMerge.merge(deletion, edit, now: 200)["kvm/desk"]?.value == .string("Desk"))
        #expect(SettingsSyncMerge.merge(edit, deletion, now: 200)["kvm/desk"]?.value == .string("Desk"))
    }

    @Test func aClockTieGoesToTheMacWhoseNameSortsLast() {
        let fromA = ["kvm/desk": record(100, "MacBook Pro 14", .string("Desk"))]
        let fromB = ["kvm/desk": record(100, "MacBook Pro 16", .string("Office"))]

        // Both Macs settle it the same way, whichever set is theirs.
        #expect(SettingsSyncMerge.merge(fromA, fromB, now: 200)["kvm/desk"]?.value == .string("Office"))
        #expect(SettingsSyncMerge.merge(fromB, fromA, now: 200)["kvm/desk"]?.value == .string("Office"))
    }

    @Test func aTieInTimeAndMacIsStillSettledTheSameEitherWay() {
        let one = ["kvm/desk": record(100, "Mac A", .string("Desk"))]
        let other = ["kvm/desk": record(100, "Mac A", .string("Office"))]

        #expect(SettingsSyncMerge.merge(one, other, now: 200) == SettingsSyncMerge.merge(other, one, now: 200))
    }

    @Test func deletionsAreKeptForNinetyDays() {
        let day = 24 * 60 * 60 * 1000
        let now = 1_000 * day
        let records = [
            "kvm/recent": record(now - 89 * day, "Mac A", nil),
            "kvm/old": record(now - 91 * day, "Mac A", nil),
            "kvm/kept": record(now - 400 * day, "Mac A", .string("Desk")),
        ]

        let merged = SettingsSyncMerge.merge(records, [:], now: now)

        #expect(Set(merged.keys) == ["kvm/recent", "kvm/kept"])
    }

    @Test func unknownFieldsAndKindsSurviveAMerge() {
        var newer = record(200, "Mac B", .object(["nickname": .string("Desk"), "color": .string("blue")]))
        newer.otherFields = ["note": .string("from a newer Overlook")]
        let merged = SettingsSyncMerge.merge(
            ["kvm/desk": record(100, "Mac A", .object(["nickname": .string("Desk")]))],
            ["kvm/desk": newer, "future/thing": record(50, "Mac B", .int(7))],
            now: 300
        )

        #expect(merged["kvm/desk"] == newer)
        #expect(merged["future/thing"]?.value == .int(7))
    }
}

// MARK: - The file and the state

@MainActor
@Suite("Sync between Macs: the file")
struct SettingsSyncFileTests {
    @Test func aFileReadsBackAsWritten() throws {
        var deleted = record(300, "Mac B", nil)
        deleted.otherFields = ["why": .string("forgotten")]
        let file = SyncFile(
            format: SyncFile.currentFormat,
            writtenBy: "MacBook Pro",
            writtenAt: Date(timeIntervalSince1970: 1_800_000_000),
            records: [
                "kvm/desk": record(100, "Mac A", .object(["nickname": .string("Desk"), "addresses": .array([])])),
                "setting/overlook.input.trackpadScrollSpeed": record(200, "Mac A", .double(2.5)),
                "kvm/gone": deleted,
            ],
            otherFields: ["comment": .string("kept")]
        )

        let read = try SyncFile.decode(try file.encoded())

        #expect(read == file)
    }

    @Test func aWholeNumberReadsTheSameFromTheSettingsAndTheFile() {
        #expect(JSONValue.double(2).syncNormalized == .int(2))
        #expect(JSONValue.double(2.5).syncNormalized == .double(2.5))
        #expect(JSONValue.object(["a": .array([.double(1)])]).syncNormalized == .object(["a": .array([.int(1)])]))
    }

    @Test func aFileFromANewerOverlookIsRefused() {
        let data = Data(#"{"format": 2, "writtenBy": "Future Mac", "records": {}}"#.utf8)
        #expect(throws: SyncFile.ReadError.newerFormat(2)) { try SyncFile.decode(data) }
        #expect(SettingsSync.message(for: SyncFile.ReadError.newerFormat(2)) == "This file was written by a newer Overlook.")
    }

    @Test func somethingElseIsUnreadable() {
        #expect(throws: SyncFile.ReadError.unreadable) { try SyncFile.decode(Data("not json".utf8)) }
        #expect(throws: SyncFile.ReadError.unreadable) { try SyncFile.decode(Data(#"{"records": {}}"#.utf8)) }
    }

    @Test func theStateReadsBackAsStored() {
        let state = SettingsSyncState(
            entries: [
                "kvm/desk": .init(record: record(100, "Mac A", .string("Desk")), local: .string("Desk")),
                "kvm/gone": .init(record: record(200, "Mac B", nil), local: nil),
            ],
            lastSynced: Date(timeIntervalSince1970: 1_800_000_000),
            otherMacName: "MacBook Pro 14"
        )

        #expect(SettingsSyncState(data: state.data) == state)
        #expect(SettingsSyncState(data: nil) == SettingsSyncState())
    }

    @Test func recordIDsNameTheirKind() {
        #expect(SyncRecordKind.kvmSetting.id("overlook.boot_key.v1/saved-192.168.0.131-443") == "kvm-setting/overlook.boot_key.v1/saved-192.168.0.131-443")
        #expect(SyncRecordKind.parse("pin/192.168.0.131:443")?.kind == .pin)
        #expect(SyncRecordKind.parse("pin/192.168.0.131:443")?.key == "192.168.0.131:443")
        #expect(SyncRecordKind.parse("future/thing") == nil)
    }
}

// MARK: - This Mac's records

@Suite("Sync between Macs: this Mac's changes")
struct SettingsSyncDiffTests {
    private let synced = SettingsSyncState.Entry(record: record(100, "Mac B", .string("Desk")), local: .string("Desk"))

    private func local(_ current: [String: JSONValue], _ state: [String: SettingsSyncState.Entry], newRecordTime: Int = 500) -> [String: SyncRecord] {
        SettingsSyncDiff.localRecords(current: current, state: state, now: 500, newRecordTime: newRecordTime, macName: "Mac A")
    }

    @Test func anUnchangedValueKeepsItsRecordAndTime() {
        #expect(local(["kvm/desk": .string("Desk")], ["kvm/desk": synced]) == ["kvm/desk": synced.record])
    }

    @Test func aChangedValueChangedNowOnThisMac() {
        #expect(local(["kvm/desk": .string("Office")], ["kvm/desk": synced]) == ["kvm/desk": record(500, "Mac A", .string("Office"))])
    }

    @Test func aValueThatWentIsADeletion() {
        #expect(local([:], ["kvm/desk": synced]) == ["kvm/desk": record(500, "Mac A", nil)])
    }

    @Test func aNewValueIsMadeAtTheTimeGiven() {
        #expect(local(["kvm/rack": .string("Rack")], [:]) == ["kvm/rack": record(500, "Mac A", .string("Rack"))])
        #expect(local(["kvm/rack": .string("Rack")], [:], newRecordTime: 0) == ["kvm/rack": record(0, "Mac A", .string("Rack"))])
    }

    @Test func aRecordThisMacCouldNotApplyIsLeftAsItIs() {
        let unapplied = SettingsSyncState.Entry(record: record(100, "Mac B", .string("?")), local: nil)
        #expect(local([:], ["kvm/odd": unapplied]) == ["kvm/odd": unapplied.record])
    }

    @Test func anEditKeepsFieldsOnlyANewerOverlookKnows() {
        let entry = SettingsSyncState.Entry(
            record: record(100, "Mac B", .object(["nickname": .string("Desk"), "color": .string("blue")])),
            local: .object(["nickname": .string("Desk")])
        )

        let records = local(["kvm/desk": .object(["nickname": .string("Office")])], ["kvm/desk": entry])

        #expect(records["kvm/desk"]?.value == .object(["nickname": .string("Office"), "color": .string("blue")]))
        #expect(records["kvm/desk"]?.modified == 500)
    }

    @Test func aFieldThisMacClearedStaysCleared() {
        let entry = SettingsSyncState.Entry(
            record: record(100, "Mac B", .object(["id": .string("desk"), "nickname": .string("Desk")])),
            local: .object(["id": .string("desk"), "nickname": .string("Desk")])
        )

        let records = local(["kvm/desk": .object(["id": .string("desk")])], ["kvm/desk": entry])

        #expect(records["kvm/desk"]?.value == .object(["id": .string("desk")]))
    }
}

// MARK: - Two Macs

@MainActor
@Suite("Sync between Macs: two Macs")
struct SettingsSyncTwoMacTests {
    let drive = SyncTestDrive()
    let clock = SyncTestClock()

    private func mac(_ name: String) -> SyncTestMac {
        SyncTestMac(name, drive: drive, clock: clock)
    }

    @Test func aMacsSetupReachesTheOtherWithoutItsSecrets() async throws {
        let a = mac("Mac A")
        let b = mac("Mac B")
        let desk = a.saveDesk()
        a.trust.adoptPin("aa11", host: SyncTestMac.lan.host, port: SyncTestMac.lan.port)
        a.addSnippet("Login", text: "admin")
        BootKeyPreferences(defaults: a.defaults).remember(.f2, forDeviceID: desk.id)
        WakeTargetPreferences(defaults: a.defaults).setDefaultMachineID("aa:bb:cc:dd:ee:ff", forDeviceID: desk.id)
        a.defaults.set(2.5, forKey: InputPreferences.Keys.trackpadScrollSpeed)
        a.defaults.set("dark", forKey: AppAppearance.key)
        a.defaults.set("usb-mic", forKey: AudioPreferences.Keys.inputDeviceUID)
        a.defaults.set("/Users/a/Shots", forKey: CapturePreferences.Keys.screenshotsFolder)

        await a.sync.sync()
        await b.sync.sync()

        let synced = try #require(b.savedDevices.first)
        #expect(b.savedDevices.count == 1)
        #expect(synced.id == desk.id)
        #expect(synced.nickname == "Desk")
        #expect(synced.addresses == [SyncTestMac.lan])
        #expect(synced.authToken.isEmpty)
        #expect(b.credentials.token(host: SyncTestMac.lan.host, port: 443) == nil)
        #expect(b.trust.pinnedFingerprint(host: SyncTestMac.lan.host, port: 443) == "aa11")
        #expect(b.snippets.snippets.map(\.name) == ["Login"])
        #expect(b.snippets.snippets.first?.text == "admin")
        #expect(BootKeyPreferences(defaults: b.defaults).key(forDeviceID: desk.id) == .f2)
        #expect(WakeTargetPreferences(defaults: b.defaults).defaultMachineID(forDeviceID: desk.id) == "aa:bb:cc:dd:ee:ff")
        #expect(b.defaults.double(forKey: InputPreferences.Keys.trackpadScrollSpeed) == 2.5)
        #expect(b.defaults.string(forKey: AppAppearance.key) == "dark")
        // This Mac's own: not synced.
        #expect(b.defaults.object(forKey: AudioPreferences.Keys.inputDeviceUID) == nil)
        #expect(b.defaults.object(forKey: CapturePreferences.Keys.screenshotsFolder) == nil)
        #expect(!drive.text.contains("token-a"))
        #expect(!drive.text.contains("usb-mic"))

        #expect(b.sync.otherMacName == "Mac A")
        #expect(b.sync.lastSynced == clock.now)
        #expect(b.sync.errorMessage == nil)
        #expect(try drive.file().writtenBy == "Mac A")
    }

    @Test func applyingTheOtherMacsChangesWritesNothingBack() async throws {
        let a = mac("Mac A")
        let b = mac("Mac B")
        a.saveDesk()
        a.addSnippet("Login", text: "admin")
        a.defaults.set(true, forKey: ConnectionPreferences.Keys.wakeDisplayOnConnect)
        await a.sync.sync()
        let written = try #require(drive.data)

        clock.advance()
        await b.sync.sync()
        clock.advance()
        await b.sync.sync()
        clock.advance()
        await a.sync.sync()

        #expect(drive.data == written)
        #expect(b.savedDevices.count == 1)
    }

    @Test func editsToDifferentThingsOnTwoMacsBothSurvive() async throws {
        let a = mac("Mac A")
        let b = mac("Mac B")
        let desk = a.saveDesk()
        await a.sync.sync()
        await b.sync.sync()

        clock.advance()
        a.catalog.saveEdits(of: desk, nickname: "Office", addresses: [SyncTestMac.lan])
        clock.advance()
        b.addSnippet("Reboot", text: #"\{Ctrl+Alt+Del}"#)
        await a.sync.sync()
        await b.sync.sync()
        await a.sync.sync()

        for side in [a, b] {
            #expect(side.savedDevices.map(\.nickname) == ["Office"])
            #expect(side.snippets.snippets.map(\.name) == ["Reboot"])
        }
    }

    @Test func theLaterEditOfTheSameKVMWins() async throws {
        let a = mac("Mac A")
        let b = mac("Mac B")
        let desk = a.saveDesk()
        await a.sync.sync()
        await b.sync.sync()

        // Mac B's edit is made, and synced, after Mac A's.
        clock.advance()
        a.catalog.saveEdits(of: desk, nickname: "Office", addresses: [SyncTestMac.lan])
        await a.sync.sync()
        clock.advance()
        let bDesk = try #require(b.savedDevices.first)
        b.catalog.saveEdits(of: bDesk, nickname: "Lab", addresses: [SyncTestMac.lan, SyncTestMac.tailnet])
        await b.sync.sync()
        await a.sync.sync()

        for side in [a, b] {
            #expect(side.savedDevices.map(\.nickname) == ["Lab"])
            #expect(side.savedDevices.first?.addresses == [SyncTestMac.lan, SyncTestMac.tailnet])
        }
    }

    @Test func aForgottenKVMGoesFromTheOtherMacToo() async throws {
        let a = mac("Mac A")
        let b = mac("Mac B")
        let desk = a.saveDesk()
        a.trust.adoptPin("aa11", host: SyncTestMac.lan.host, port: SyncTestMac.lan.port)
        await a.sync.sync()
        await b.sync.sync()
        #expect(b.savedDevices.count == 1)

        clock.advance()
        a.catalog.forgetDevice(desk)
        await a.sync.sync()
        await b.sync.sync()

        #expect(b.savedDevices.isEmpty)
        #expect(b.trust.pinnedFingerprint(host: SyncTestMac.lan.host, port: 443) == nil)
        #expect(try drive.file().records[SyncRecordKind.kvm.id(desk.id)]?.isDeleted == true)
    }

    @Test func aSyncedPinNeverReplacesOrRemovesThisMacsOwnForAnAddressInUse() async throws {
        let a = mac("Mac A")
        let b = mac("Mac B")
        _ = a.saveDesk()
        a.trust.adoptPin("aa11", host: SyncTestMac.lan.host, port: SyncTestMac.lan.port)
        await a.sync.sync()
        await b.sync.sync()
        #expect(b.trust.pinnedFingerprint(host: SyncTestMac.lan.host, port: 443) == "aa11")

        // The other Mac (or whoever can write the file) holds the address to another certificate.
        clock.advance()
        a.trust.reset(host: SyncTestMac.lan.host, port: SyncTestMac.lan.port)
        a.trust.adoptPin("ff99", host: SyncTestMac.lan.host, port: SyncTestMac.lan.port)
        await a.sync.sync()
        await b.sync.sync()
        #expect(b.trust.pinnedFingerprint(host: SyncTestMac.lan.host, port: 443) == "aa11")

        // Or takes the pin away while the KVM is still saved.
        clock.advance()
        a.trust.reset(host: SyncTestMac.lan.host, port: SyncTestMac.lan.port)
        await a.sync.sync()
        await b.sync.sync()
        #expect(b.trust.pinnedFingerprint(host: SyncTestMac.lan.host, port: 443) == "aa11")
        #expect(b.savedDevices.count == 1)
    }

    @Test func aDeletionOlderThanTheOtherMacsEditLosesToIt() async throws {
        let a = mac("Mac A")
        let b = mac("Mac B")
        let desk = a.saveDesk()
        await a.sync.sync()
        await b.sync.sync()

        clock.advance()
        a.catalog.forgetDevice(desk)
        await a.sync.sync()
        clock.advance()
        let bDesk = try #require(b.savedDevices.first)
        b.catalog.saveEdits(of: bDesk, nickname: "Kept", addresses: [SyncTestMac.lan])
        await b.sync.sync()
        await a.sync.sync()

        #expect(a.savedDevices.map(\.nickname) == ["Kept"])
        #expect(b.savedDevices.map(\.nickname) == ["Kept"])
    }

    @Test func aSecretSnippetSyncsItsNameAndFlagsButNeverItsText() async throws {
        let a = mac("Mac A")
        let b = mac("Mac B")
        a.addSnippet("Root", text: "hunter2", secret: true)

        await a.sync.sync()
        await b.sync.sync()

        #expect(!drive.text.contains("hunter2"))
        let synced = try #require(b.snippets.snippets.first)
        #expect(synced.name == "Root")
        #expect(synced.isSecret)
        #expect(synced.text == "")
        #expect(b.secrets.texts.isEmpty)

        // Typed in on this Mac: kept in this Mac's keychain, and nothing to sync.
        var typed = synced
        typed.text = "hunter3"
        b.snippets.update(typed)
        clock.advance()
        await b.sync.sync()
        #expect(!drive.text.contains("hunter3"))
        #expect(try drive.file().writtenBy == "Mac A")
    }

    @Test func fieldsFromANewerOverlookSurviveAnEditHere() async throws {
        let a = mac("Mac A")
        let b = mac("Mac B")
        let desk = a.saveDesk()
        await a.sync.sync()

        // A newer Overlook on another Mac adds a field to the KVM's record.
        var file = try drive.file()
        let id = SyncRecordKind.kvm.id(desk.id)
        var newer = try #require(file.records[id])
        guard case .object(var fields)? = newer.value else {
            Issue.record("The KVM's record isn't an object")
            return
        }
        fields["color"] = .string("blue")
        newer.value = .object(fields)
        newer.modified += 1
        newer.modifiedBy = "Mac Z"
        file.records[id] = newer
        try drive.write(file)

        await b.sync.sync()
        clock.advance()
        let bDesk = try #require(b.savedDevices.first)
        b.catalog.saveEdits(of: bDesk, nickname: "Office", addresses: [SyncTestMac.lan])
        await b.sync.sync()

        let value = try drive.file().records[id]?.value
        #expect(value?["nickname"] == .string("Office"))
        #expect(value?["color"] == .string("blue"))
    }

    @Test func aFileFromANewerOverlookIsNeverWrittenOver() async throws {
        let a = mac("Mac A")
        a.saveDesk()
        try FileManager.default.createDirectory(at: drive.location.folder, withIntermediateDirectories: true)
        let future = Data(#"{"format": 2, "writtenBy": "Future Mac", "records": {}}"#.utf8)
        try future.write(to: drive.location.file)

        await a.sync.sync()

        #expect(a.sync.errorMessage == "This file was written by a newer Overlook.")
        #expect(a.sync.displayedError == "This file was written by a newer Overlook.")
        #expect(drive.data == future)
        #expect(a.sync.lastSynced == nil)
    }

    @Test func aJoiningMacTakesTheFilesVersionOfWhatBothHave() async throws {
        let a = mac("Mac A")
        let b = mac("Mac B")
        a.saveDesk()
        await a.sync.sync()

        // Mac B had the same KVM saved under another name before it turned sync on.
        clock.advance()
        let bDesk = b.saveDesk()
        b.catalog.saveEdits(of: bDesk, nickname: "Old Name", addresses: [SyncTestMac.lan])
        b.addSnippet("Only on B", text: "b")
        await b.sync.sync()

        #expect(b.savedDevices.map(\.nickname) == ["Desk"])
        #expect(b.snippets.snippets.map(\.name) == ["Only on B"])
        #expect(try drive.file().records.values.contains { $0.value?["name"] == .string("Only on B") })
    }
}

// MARK: - The switch, export and import

@MainActor
@Suite("Sync between Macs: settings")
struct SettingsSyncSettingsTests {
    let clock = SyncTestClock()

    @Test func withoutICloudDriveTheSwitchStaysOff() {
        let drive = SyncTestDrive(exists: false)
        let mac = SyncTestMac("Mac A", drive: drive, clock: clock)

        #expect(!mac.sync.isEnabled)
        #expect(!mac.sync.isICloudDriveAvailable)
        #expect(mac.sync.displayedError == "iCloud Drive isn't turned on for this Mac.")
        #expect(mac.defaults.bool(forKey: SettingsSync.Keys.enabled) == false)
    }

    @Test func turningTheSwitchOffKeepsItOff() {
        let drive = SyncTestDrive()
        let mac = SyncTestMac("Mac A", drive: drive, clock: clock)
        #expect(mac.sync.isEnabled)
        #expect(mac.defaults.bool(forKey: SettingsSync.Keys.enabled))

        mac.sync.setEnabled(false)

        #expect(!mac.sync.isEnabled)
        #expect(mac.sync.displayedError == nil)
    }

    @Test func importMergesAndCountsWhatChanged() async throws {
        let drive = SyncTestDrive()
        let a = SyncTestMac("Mac A", drive: drive, clock: clock)
        a.saveDesk()
        a.addSnippet("Login", text: "admin")
        a.addSnippet("Root", text: "hunter2", secret: true)
        let exported = try await a.sync.exportData()
        #expect(!String(decoding: exported, as: UTF8.self).contains("hunter2"))
        #expect(!String(decoding: exported, as: UTF8.self).contains("token-a"))

        let other = SyncTestDrive()
        let c = SyncTestMac("Mac C", drive: other, clock: clock)
        c.sync.setEnabled(false)
        let first = try await c.sync.importData(exported)

        #expect(first == SettingsSync.ImportResult(kvms: 1, snippets: 2))
        #expect(c.savedDevices.map(\.nickname) == ["Desk"])
        #expect(c.snippets.snippets.map(\.name) == ["Login", "Root"])
        #expect(try await c.sync.importData(exported) == SettingsSync.ImportResult(kvms: 0, snippets: 0))
    }

    @Test func importRefusesAFileFromANewerOverlook() async {
        let drive = SyncTestDrive()
        let mac = SyncTestMac("Mac A", drive: drive, clock: clock)
        let future = Data(#"{"format": 9, "records": {}}"#.utf8)

        await #expect(throws: SyncFile.ReadError.newerFormat(9)) { try await mac.sync.importData(future) }
    }

    @Test func theSectionsWords() {
        #expect(SettingsSyncText.header == "Sync between Macs")
        #expect(SettingsSyncText.toggle == "Sync through iCloud Drive")
        #expect(SettingsSyncText.keychainCaption == "Passwords and secret snippets stay in this Mac's Keychain: sign in to each KVM once per Mac.")
        #expect(SettingsSyncText.imported(kvms: 2, snippets: 3) == "Imported 2 KVMs and 3 snippets.")
        #expect(SettingsSyncText.imported(kvms: 1, snippets: 1) == "Imported 1 KVM and 1 snippet.")
        #expect(SettingsSyncText.imported(kvms: 0, snippets: 0) == "Imported 0 KVMs and 0 snippets.")
    }

    @Test func theLastSyncedLine() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(SettingsSyncText.lastSynced(nil, with: "MacBook Pro", now: now) == "Not synced yet")
        #expect(SettingsSyncText.lastSynced(now.addingTimeInterval(-5), with: "MacBook Pro 14", now: now) == "Last synced: just now · with \"MacBook Pro 14\"")
        #expect(SettingsSyncText.lastSynced(now, with: nil, now: now) == "Last synced: just now")
        #expect(SettingsSyncText.lastSynced(now.addingTimeInterval(-600), with: nil, now: now) != "Last synced: just now")
    }

    @Test func theSettingsThatSyncLeaveOutThisMacsOwn() {
        let keys = SyncedSetting.macSettings(defaults: ScratchDefaults().defaults).map(\.key)
        #expect(keys.contains(InputPreferences.Keys.trackpadScrollSpeed))
        #expect(keys.contains(AppAppearance.key))
        #expect(!keys.contains(AudioPreferences.Keys.inputDeviceUID))
        #expect(!keys.contains(AudioPreferences.Keys.outputDeviceUID))
        #expect(!keys.contains(CapturePreferences.Keys.screenshotsFolder))
        #expect(!keys.contains(CapturePreferences.Keys.recordingsFolder))
        #expect(!keys.contains(SettingsSync.Keys.enabled))
        #expect(!keys.contains(SettingsSync.Keys.state))
        #expect(Set(keys).count == keys.count)
        #expect(keys.contains(NotificationPreferences.Keys.enabled))
        #expect(keys.contains(NotificationKind.pictureBack.defaultsKey))
        #expect(SyncedSetting.perKVMKeys == ["overlook.boot_key.v1", "overlook.wake_default.v1", "overlook.slow_typing.v1", "overlook.command_tap.v1",
            "overlook.playback_volume.v1", "overlook.playback_muted.v1",
        ])
    }
}
