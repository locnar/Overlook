import CoreVideo
import Foundation
@testable import Overlook

/// A `UserDefaults` suite of its own for one test, removed again when the test lets go of it.
/// Nothing under test may read or write the app's own defaults: the test host *is* the app, so
/// `.standard` is the operator's real settings.
final class ScratchDefaults {
    let suiteName = "OverlookTests.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            fatalError("Could not create a defaults suite named \(suiteName)")
        }
        self.defaults = defaults
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }
}

/// An in-memory stand-in for the keychain, so catalog tests never touch the login keychain.
final class FakeCredentialStore: DeviceCredentialStore {
    var tokens: [String: String] = [:]
    var passwords: [String: String] = [:]
    /// Set to make `setToken` fail, as a keychain that refuses the write would.
    var refusesWrites = false
    private(set) var deletedTokens: [String] = []
    private(set) var deletedPasswords: [String] = []
    /// Every `setPassword`, by host:port, in order.
    private(set) var savedPasswords: [String] = []

    static func key(host: String, port: Int) -> String {
        "\(host.lowercased()):\(port)"
    }

    func token(host: String, port: Int) -> String? {
        tokens[Self.key(host: host, port: port)]
    }

    @discardableResult
    func setToken(_ token: String, host: String, port: Int) -> Bool {
        guard !refusesWrites else { return false }
        let key = Self.key(host: host, port: port)
        if token.isEmpty {
            tokens.removeValue(forKey: key)
        } else {
            tokens[key] = token
        }
        return true
    }

    func deleteToken(host: String, port: Int) {
        let key = Self.key(host: host, port: port)
        tokens.removeValue(forKey: key)
        deletedTokens.append(key)
    }

    func password(host: String, port: Int) -> String? {
        passwords[Self.key(host: host, port: port)]
    }

    func setPassword(_ password: String, host: String, port: Int) {
        let key = Self.key(host: host, port: port)
        passwords[key] = password
        savedPasswords.append(key)
    }

    func deletePassword(host: String, port: Int) {
        let key = Self.key(host: host, port: port)
        passwords.removeValue(forKey: key)
        deletedPasswords.append(key)
    }
}

/// The record format earlier versions wrote under `overlook.saved_devices.v1`, one per host:port,
/// spelled out here rather than borrowed from the app, so a change to the stored format fails a
/// test instead of silently changing with it.
struct StoredDeviceRecord: Codable, Equatable {
    var host: String
    var port: Int
    var name: String
    var type: String
    var authToken: String?
    var capabilities: [String]
}

/// The record format `KVMDeviceManager` writes under `overlook.saved_devices.v2`, one per device
/// with all of its addresses; spelled out here for the same reason.
struct StoredDeviceRecordV2: Codable, Equatable {
    struct Address: Codable, Equatable {
        var host: String
        var port: Int
    }

    var id: String
    var nickname: String?
    var addresses: [Address]
    var lastUsed: Address?
    var type: String
    var capabilities: [String]
}

enum Fixtures {
    static let legacySavedDevicesKey = "overlook.saved_devices.v1"
    static let legacyBackupKey = "overlook.saved_devices.v1.backup"
    static let savedDevicesKey = "overlook.saved_devices.v2"

    static func device(
        id: String = "manual-test",
        nickname: String? = "Test KVM",
        host: String = "192.0.2.10",
        port: Int = 443,
        addresses: [DeviceAddress] = [],
        type: KVMDeviceType = .glinetComet,
        authToken: String = ""
    ) -> KVMDevice {
        KVMDevice(
            id: id,
            nickname: nickname,
            host: host,
            port: port,
            addresses: addresses,
            type: type,
            authToken: authToken,
            capabilities: [.videoStreaming, .keyboardInput, .mouseInput]
        )
    }

    /// Records as a version before multi-address devices saved them.
    static func writeLegacyRecords(_ records: [StoredDeviceRecord], to defaults: UserDefaults) throws {
        defaults.set(try JSONEncoder().encode(records), forKey: legacySavedDevicesKey)
    }

    static func readLegacyRecords(from defaults: UserDefaults) throws -> [StoredDeviceRecord] {
        guard let data = defaults.data(forKey: legacySavedDevicesKey) else { return [] }
        return try JSONDecoder().decode([StoredDeviceRecord].self, from: data)
    }

    static func readRecords(from defaults: UserDefaults) throws -> [StoredDeviceRecordV2] {
        guard let data = defaults.data(forKey: savedDevicesKey) else { return [] }
        return try JSONDecoder().decode([StoredDeviceRecordV2].self, from: data)
    }

    static func writeRecords(_ records: [StoredDeviceRecordV2], to defaults: UserDefaults) throws {
        defaults.set(try JSONEncoder().encode(records), forKey: savedDevicesKey)
    }

    /// A catalog on `scratch`'s defaults, `credentials`, and a trust store of its own.
    @MainActor
    static func catalog(_ scratch: ScratchDefaults, credentials: FakeCredentialStore = FakeCredentialStore(), trust: DeviceTrustStore? = nil) -> KVMDeviceManager {
        KVMDeviceManager(defaults: scratch.defaults, credentials: credentials, trustStore: trust ?? trustStore(scratch))
    }

    /// A trust store backed by its own scratch suite, so `forgetDevice` cannot drop a real pin.
    static func trustStore(_ scratch: ScratchDefaults) -> DeviceTrustStore {
        DeviceTrustStore(defaults: scratch.defaults)
    }
}

/// Stands in for the parts of a connect that reach outside the app (`LiveSessionLink`). Each step
/// is recorded with what the session looked like at that moment, and signing in points the
/// session's connection at the device the way `SessionConnection.connectToDevice` does — saved
/// in the catalog under its `saved-` id when one is given — with no network involved.
@MainActor
final class RecordingSessionLink: ConsoleSessionLink {
    enum Step: Equatable {
        case signIn(host: String, password: String?)
        case startInput
        case startStream(host: String)
        case checkToken
        case restartStream(host: String, reason: String)
        case hangUp
        case stopInput
        case shutDown
    }

    struct Entry {
        let step: Step
        /// Whether the session was recording when the step ran.
        let wasRecording: Bool
        /// The device the session's connection held when the step ran.
        let device: KVMDevice?
    }

    private(set) var entries: [Entry] = []
    var steps: [Step] { entries.map(\.step) }

    /// Saves a signed-in device here, as a real connect does, when set.
    var catalog: KVMDeviceManager?
    /// Thrown from `signIn` instead of signing in.
    var signInError: Error?
    /// Thrown from `startStream`.
    var streamError: Error?
    /// What `isTokenRejected` answers: whether the device has forgotten the session's token.
    var rejectsToken = false
    /// The client a sign-in gives the session; one for the device's own address when nil.
    var client: (() throws -> GLKVMClient)?
    /// Runs inside `signIn`, before it returns or throws: while the connect is under way.
    var duringSignIn: (@MainActor (ConsoleSession) async -> Void)?
    /// Runs inside `startInput`, as the live link's wait on the KVM does.
    var duringStartInput: (@MainActor (ConsoleSession) async -> Void)?

    init(catalog: KVMDeviceManager? = nil) {
        self.catalog = catalog
    }

    private func record(_ step: Step, _ session: ConsoleSession) {
        entries.append(Entry(
            step: step,
            wasRecording: session.captureManager.isRecording,
            device: session.connection.connectedDevice
        ))
    }

    func signIn(_ session: ConsoleSession, to device: KVMDevice, password: String?, savePassword: Bool, twoFactorCode: String?) async throws -> KVMDevice {
        record(.signIn(host: device.host, password: password), session)
        await duringSignIn?(session)
        if let signInError { throw signInError }

        var saved = device
        if let catalog {
            saved = catalog.persistDevice(device)
        } else {
            saved.id = "saved-\(device.host)-\(device.port)"
        }
        session.connection.connectedDevice = saved
        session.connection.glkvmClient = try client?() ?? GLKVMClient(device: saved)
        return saved
    }

    func startInput(_ session: ConsoleSession) async {
        record(.startInput, session)
        await duringStartInput?(session)
    }

    func startStream(_ session: ConsoleSession, to device: KVMDevice) async throws {
        record(.startStream(host: device.host), session)
        if let streamError { throw streamError }
    }

    func isTokenRejected(_ session: ConsoleSession) async -> Bool {
        record(.checkToken, session)
        return rejectsToken
    }

    func restartStream(_ session: ConsoleSession, to device: KVMDevice, reason: String) async {
        record(.restartStream(host: device.host, reason: reason), session)
    }

    func hangUp(_ session: ConsoleSession) {
        record(.hangUp, session)
    }

    func stopInput(_ session: ConsoleSession) {
        record(.stopInput, session)
    }

    func shutDown(_ session: ConsoleSession) async {
        record(.shutDown, session)
    }
}

struct TestError: Error, Equatable {
    let name: String
}

// MARK: - A device's HTTP API, answered in the test

/// Stands in for a device's HTTP API. A client from `makeClient()` sends its requests here rather
/// than to the network: `StubURLProtocol` hands each one to `handler` and records it.
///
/// Each stub has a host of its own, so tests running in parallel never answer each other's
/// requests, and the host is under `.invalid`, so a request that got past the stub could not
/// reach anything either.
final class StubDevice: @unchecked Sendable {
    struct Request: Sendable {
        let method: String
        let path: String
        let query: [String: String]
        let body: Data

        var bodyText: String { String(decoding: body, as: UTF8.self) }
        var bodyJSON: JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: body) }
    }

    struct Response: Sendable {
        var status = 200
        var body: Data
        /// Sent besides `Content-Type: application/json`.
        var headers: [String: String] = [:]

        /// kvmd's success envelope: `{"ok": true, "result": …}`.
        static func ok(_ result: JSONValue = .object([:])) -> Response {
            let envelope = JSONValue.object(["ok": .bool(true), "result": result])
            return Response(body: (try? JSONEncoder().encode(envelope)) ?? Data())
        }
    }

    typealias Handler = @Sendable (Request) async throws -> Response

    let host = "stub-\(UUID().uuidString.lowercased()).invalid"

    private let lock = NSLock()
    private var handler: Handler
    private var received: [Request] = []
    private var cancelled: [Request] = []

    init(handler: @escaping Handler = { _ in .ok() }) {
        self.handler = handler
        StubURLProtocol.register(self)
    }

    deinit {
        StubURLProtocol.unregister(host: host)
    }

    /// Every request that reached the stub, in the order they arrived.
    var requests: [Request] { lock.withLock { received } }
    /// Requests the client gave up on (its task was cancelled) before they were answered.
    var cancelledRequests: [Request] { lock.withLock { cancelled } }

    func requests(to path: String) -> [Request] {
        requests.filter { $0.path == path }
    }

    func setHandler(_ handler: @escaping Handler) {
        lock.withLock { self.handler = handler }
    }

    func makeClient(log: SessionLog? = nil) throws -> GLKVMClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return try GLKVMClient(host: host, port: 443, log: log, sessionConfiguration: configuration)
    }

    fileprivate func handle(_ request: Request) async throws -> Response {
        let handler = lock.withLock {
            received.append(request)
            return self.handler
        }
        return try await handler(request)
    }

    fileprivate func noteCancelled(_ request: Request) {
        lock.withLock { cancelled.append(request) }
    }
}

/// Answers requests for the hosts of live `StubDevice`s; any other request is refused.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private final class WeakDevice {
        weak var device: StubDevice?
        init(_ device: StubDevice) { self.device = device }
    }

    private static let registryLock = NSLock()
    private static var devices: [String: WeakDevice] = [:]

    static func register(_ device: StubDevice) {
        registryLock.withLock { devices[device.host] = WeakDevice(device) }
    }

    static func unregister(host: String) {
        registryLock.withLock { devices[host] = nil }
    }

    private static func device(for host: String) -> StubDevice? {
        registryLock.withLock { devices[host]?.device }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        // Claims every request of a session configured with it, so none can go to the network;
        // one for an unknown host fails in `startLoading`.
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    private let stateLock = NSLock()
    private var work: Task<Void, Never>?
    private var isDone = false
    private var recorded: StubDevice.Request?
    private weak var device: StubDevice?

    override func startLoading() {
        guard let url = request.url, let host = url.host, let device = Self.device(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        var query: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        let recorded = StubDevice.Request(
            method: request.httpMethod ?? "GET",
            path: url.path,
            query: query,
            body: Self.body(of: request)
        )
        stateLock.withLock {
            self.recorded = recorded
            self.device = device
        }
        let task = Task {
            do {
                let response = try await device.handle(recorded)
                self.finish(with: response, url: url)
            } catch {
                self.finish(with: error)
            }
        }
        stateLock.withLock { work = task }
    }

    override func stopLoading() {
        let (task, wasDone, recorded, device) = stateLock.withLock {
            let wasDone = isDone
            isDone = true
            return (work, wasDone, self.recorded, self.device)
        }
        task?.cancel()
        if !wasDone, let recorded {
            device?.noteCancelled(recorded)
        }
    }

    /// True once, for whichever of an answer and a cancellation comes first.
    private func markDone() -> Bool {
        stateLock.withLock {
            guard !isDone else { return false }
            isDone = true
            return true
        }
    }

    private func finish(with response: StubDevice.Response, url: URL) {
        guard markDone() else { return }
        let http = HTTPURLResponse(
            url: url,
            statusCode: response.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"].merging(response.headers) { _, extra in extra }
        )!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func finish(with error: Error) {
        guard markDone() else { return }
        client?.urlProtocol(self, didFailWithError: error)
    }

    /// URLSession hands a protocol the body as a stream, not as `httpBody`.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// Holds whoever waits on it until it is opened; for keeping a stubbed request unanswered.
actor Latch {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        let resumed = waiting
        waiting.removeAll()
        resumed.forEach { $0.resume() }
    }
}

/// Polls `condition` until it holds or `timeout` passes; returns whether it held.
@MainActor
@discardableResult
func waitUntil(timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return true
}

/// The device's user config as kvmd keeps it: `get_config` returns the file, and `set_config`
/// replaces the whole file with the request body (`_write_user_config` opens it with "w").
final class FakeUserConfig: @unchecked Sendable {
    private let lock = NSLock()
    private var file: GLKVMJSONObject
    /// Held before each `get_config` answer, when set, so a test can make two writes overlap.
    var readDelay: Duration?
    /// Waited on before each `set_config` answer, when set, so a test can hold a write open.
    var writeLatch: Latch?

    init(_ file: GLKVMJSONObject) {
        self.file = file
    }

    var stored: GLKVMJSONObject {
        get { lock.withLock { file } }
        set { lock.withLock { file = newValue } }
    }

    func handle(_ request: StubDevice.Request) async throws -> StubDevice.Response {
        switch request.path {
        case "/api/system/get_config":
            if let readDelay {
                try await Task.sleep(for: readDelay)
            }
            return .ok(.object(["success": .bool(true), "config": .object(stored)]))
        case "/api/system/set_config":
            guard case .object(let written)? = request.bodyJSON else {
                return StubDevice.Response(status: 400, body: Data())
            }
            if let writeLatch {
                await writeLatch.wait()
            }
            stored = written
            return .ok(.object(["success": .bool(true), "config": .object(written)]))
        default:
            return .ok()
        }
    }
}

extension StubDevice {
    convenience init(config: FakeUserConfig) {
        self.init { request in try await config.handle(request) }
    }
}

/// A settings panel's behaviour wired to a stubbed device, with nothing else of a window around it.
@MainActor
struct SettingsPanelFixture {
    let scratch = ScratchDefaults()
    let device: StubDevice
    let model = WebUISettingsPanelModel()
    let connection: SessionConnection
    let input: InputManager
    let actions: WebUISettingsActions

    init(device: StubDevice, config: GLKVMJSONObject) throws {
        self.device = device
        let catalog = KVMDeviceManager(
            defaults: scratch.defaults,
            credentials: FakeCredentialStore(),
            trustStore: Fixtures.trustStore(scratch)
        )
        connection = SessionConnection(catalog: catalog)
        connection.glkvmClient = try device.makeClient()
        input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        actions = WebUISettingsActions(
            model: model,
            webRTCManager: WebRTCManager(),
            inputManager: input,
            connection: connection
        )
        model.config = try JSONDecoder().decode(GLKVMSystemConfig.self, from: JSONEncoder().encode(config))
    }
}

/// A log that keeps its lines in order, synchronously, for code that takes any `ConnectionLogging`.
/// `ConnectionLog.inMemory()` publishes to its ring on the main actor, a hop a test would have to
/// wait for.
final class RecordingConnectionLog: ConnectionLogging, @unchecked Sendable {
    struct Line: Equatable {
        let level: ConnectionLogLevel
        let category: ConnectionLogCategory
        let message: String
    }

    private let lock = NSLock()
    private var recorded: [Line] = []

    func log(_ level: ConnectionLogLevel, _ category: ConnectionLogCategory, _ message: String) {
        lock.lock()
        recorded.append(Line(level: level, category: category, message: message))
        lock.unlock()
    }

    var lines: [Line] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    var messages: [String] { lines.map(\.message) }
    var errors: [String] { lines.filter { $0.level == .error }.map(\.message) }
}

// MARK: - Keyboard layouts

/// A keyboard layout as a table: what each key (`NSEvent.keyCode`) types, and what it types with
/// ⌘ held where that differs ("Dvorak – QWERTY ⌘").
struct TableKeyLayout: ShortcutKeyLayout {
    var isASCIICapable = true
    var plain: [UInt16: Character]
    var command: [UInt16: Character]? = nil

    func character(keyCode: UInt16, commandHeld: Bool) -> Character? {
        (commandHeld ? (command ?? plain) : plain)[keyCode]
    }
}

/// The layout in use and the ASCII-capable one, as the tests choose them; nil for one that can't
/// be read.
struct FakeShortcutLayouts: ShortcutLayoutSource {
    var current: ShortcutKeyLayout?
    var asciiCapable: ShortcutKeyLayout?

    func currentLayout() -> ShortcutKeyLayout? { current }
    func asciiCapableLayout() -> ShortcutKeyLayout? { asciiCapable }

    /// `layout` in use; when it has no Latin letters, U.S. is the ASCII-capable layout.
    static func using(_ layout: TableKeyLayout) -> FakeShortcutLayouts {
        FakeShortcutLayouts(current: layout, asciiCapable: layout.isASCIICapable ? layout : TestKeyboardLayouts.us)
    }

    static let us = using(TestKeyboardLayouts.us)
}

/// Layouts the tests type on, by key code (U.S. ANSI positions: 8 is the key labelled C).
enum TestKeyboardLayouts {
    /// Key codes in U.S. order: what the keys of each row type on a U.S. layout.
    private static let rows: [([UInt16], String)] = [
        ([50, 18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24], "`1234567890-="),
        ([12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30, 42], "qwertyuiop[]\\"),
        ([0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39], "asdfghjkl;'"),
        ([6, 7, 8, 9, 11, 45, 46, 43, 47, 44], "zxcvbnm,./"),
    ]

    private static func table(_ rowsTyped: [String]) -> [UInt16: Character] {
        var table: [UInt16: Character] = [:]
        for ((codes, _), typed) in zip(rows, rowsTyped) {
            for (code, character) in zip(codes, typed) {
                table[code] = character
            }
        }
        table[49] = " "
        return table
    }

    static let usTable = table(rows.map(\.1))
    static let dvorakTable = table(["`1234567890[]", "',.pyfgcrl/=\\", "aoeuidhtns-", ";qjkxbmwvz"])

    static let us = TableKeyLayout(plain: usTable)
    /// On Dvorak, C is on the key labelled I (34) and the key labelled C (8) types J.
    static let dvorak = TableKeyLayout(plain: dvorakTable)
    /// Dvorak, but U.S. while ⌘ is held.
    static let dvorakQWERTYCommand = TableKeyLayout(plain: dvorakTable, command: usTable)
    /// French AZERTY: A and Q swap, Z and W swap, M is right of L.
    static let azerty = TableKeyLayout(plain: table(["@&é\"'(§è!çà)-", "azertyuiop^$`", "qsdfghjklmù", "wxcvbn,;:="]))
    /// Russian ЙЦУКЕН: no Latin letters at all (С on the key labelled C is Cyrillic).
    static let russian = TableKeyLayout(
        isASCIICapable: false,
        plain: table(["ё1234567890-=", "йцукенгшщзхъ\\", "фывапролджэ", "ячсмитьбю."])
    )
}

// MARK: - EDID decoding

/// What an EDID's base block says about the monitor: the manufacturer code, the name and the
/// preferred timing. Catalog labels are built from these facts, and the EDID generator's tests
/// read its output back with it.
struct DecodedEDID: Equatable {
    /// The three-letter PNP manufacturer code from bytes 8–9 (e.g. "AOC").
    let manufacturer: String
    /// The monitor name descriptor (tag 0xFC), trimmed, or nil when the EDID has none.
    let name: String?
    /// The preferred timing: the first detailed timing descriptor.
    let width: Int
    let height: Int
    let refreshHz: Double
    let interlaced: Bool
    /// The preferred timing's pixel clock in kHz, and its total pixels per line and lines per frame.
    let pixelClockKHz: Int
    let hTotal: Int
    let vTotal: Int

    /// Decodes `bytes` (at least the 128-byte base block), or nil when there is no detailed timing.
    init?(_ bytes: [UInt8]) {
        guard bytes.count >= 128 else { return nil }
        let code = UInt16(bytes[8]) << 8 | UInt16(bytes[9])
        manufacturer = String([10, 5, 0].map { shift in
            Character(UnicodeScalar(UInt8((code >> shift) & 0x1f) + 64))
        })

        var timing: (width: Int, height: Int, refresh: Double, interlaced: Bool, clock: Int, hTotal: Int, vTotal: Int)?
        var name: String?
        for offset in [54, 72, 90, 108] {
            let d = Array(bytes[offset..<(offset + 18)]) // swiftlint:disable:this identifier_name
            let pixelClock = Int(d[0]) | Int(d[1]) << 8 // in 10 kHz units; 0 means a text/other descriptor
            if pixelClock != 0 {
                guard timing == nil else { continue }
                let hActive = Int(d[2]) | Int(d[4] & 0xf0) << 4
                let hBlank = Int(d[3]) | Int(d[4] & 0x0f) << 8
                let vActive = Int(d[5]) | Int(d[7] & 0xf0) << 4
                let vBlank = Int(d[6]) | Int(d[7] & 0x0f) << 8
                let refresh = Double(pixelClock) * 10_000 / Double((hActive + hBlank) * (vActive + vBlank))
                timing = (hActive, vActive, refresh, d[17] & 0x80 != 0, pixelClock * 10, hActive + hBlank, vActive + vBlank)
            } else if d[3] == 0xfc, name == nil {
                let text = d[5..<18].prefix { $0 != 0x0a }
                name = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            }
        }
        guard let timing else { return nil }
        self.name = name
        width = timing.width
        height = timing.height
        refreshHz = timing.refresh
        interlaced = timing.interlaced
        pixelClockKHz = timing.clock
        hTotal = timing.hTotal
        vTotal = timing.vTotal
    }
}

/// The bytes of a hex blob in the catalog's format: two-digit hex bytes separated by whitespace.
func edidBytes(_ blob: String) -> [UInt8] {
    blob.split(whereSeparator: { $0.isWhitespace }).compactMap { UInt8($0, radix: 16) }
}

// MARK: - Synthetic frames

/// Small pixel buffers with a known pattern, for the recorder, the cropper and screenshots: each
/// luma (or BGRA) value says where in the frame it came from, so a crop can be checked by reading
/// its first pixel.
enum SyntheticFrames {
    /// The luma at (x, y): distinct along a row and down a column for small frames.
    static func luma(x: Int, y: Int) -> UInt8 {
        UInt8(truncatingIfNeeded: x &+ 3 &* y)
    }

    /// The Cb/Cr pair at chroma position (x, y), one per 2 × 2 luma block.
    static func chroma(x: Int, y: Int) -> (cb: UInt8, cr: UInt8) {
        (UInt8(truncatingIfNeeded: 5 &* x &+ y), UInt8(truncatingIfNeeded: x &+ 7 &* y))
    }

    /// The BGRA pixel at (x, y): blue is x, green is y (each mod 256), red 0x40, opaque.
    static func bgra(x: Int, y: Int) -> (b: UInt8, g: UInt8, r: UInt8, a: UInt8) {
        (UInt8(truncatingIfNeeded: x), UInt8(truncatingIfNeeded: y), 0x40, 0xff)
    }

    /// A `width` × `height` buffer in `format` (NV12 in either range, or 32BGRA) filled with the
    /// pattern; nil for another format or if it can't be made.
    static func pixelBuffer(
        width: Int,
        height: Int,
        format: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    ) -> CVPixelBuffer? {
        var created: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attributes as CFDictionary, &created) == kCVReturnSuccess,
              let buffer = created else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            guard let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
                  let chromaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
            let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            for y in 0..<height {
                let row = (lumaBase + y * lumaStride).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    row[x] = luma(x: x, y: y)
                }
            }
            let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            for y in 0..<CVPixelBufferGetHeightOfPlane(buffer, 1) {
                let row = (chromaBase + y * chromaStride).assumingMemoryBound(to: UInt8.self)
                for x in 0..<CVPixelBufferGetWidthOfPlane(buffer, 1) {
                    let pair = chroma(x: x, y: y)
                    row[2 * x] = pair.cb
                    row[2 * x + 1] = pair.cr
                }
            }
        case kCVPixelFormatType_32BGRA:
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height {
                let row = (base + y * stride).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    let pixel = bgra(x: x, y: y)
                    row[4 * x] = pixel.b
                    row[4 * x + 1] = pixel.g
                    row[4 * x + 2] = pixel.r
                    row[4 * x + 3] = pixel.a
                }
            }
        default:
            return nil
        }
        return buffer
    }

    /// The byte at (x, y) of `plane` (0 for a packed buffer), or nil outside it.
    static func byte(in buffer: CVPixelBuffer, plane: Int, x: Int, y: Int) -> UInt8? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let planar = CVPixelBufferIsPlanar(buffer)
        guard let base = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, plane) : CVPixelBufferGetBaseAddress(buffer) else {
            return nil
        }
        let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) : CVPixelBufferGetBytesPerRow(buffer)
        let rows = planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
        guard x >= 0, y >= 0, y < rows, x < stride else { return nil }
        return base.load(fromByteOffset: y * stride + x, as: UInt8.self)
    }
}
