import Foundation

/// Anonymous usage events on their own: call `UsageTelemetry.start` once at launch.
///
/// Order of checks before anything leaves the device: the person's choice (`TelemetryConsent`, on by default),
/// then the remote kill switch (`RemoteSwitch`). Turning sharing off deletes events not yet sent.
/// magrathean-telemetry builds crash reporting on top of this through `onSwitchChanged` and `onSharingTurnedOff`.
@MainActor
public final class UsageTelemetry {
    public struct Configuration: Sendable {
        /// Lower-case app slug: `nodex`, `termex`, `codexex`, `tescam`, `trackex`, `unsaid`.
        public var app: String
        /// The Umami website; nil leaves usage events off.
        public var usage: UsageReporter.Configuration?
        public var remoteSwitchURL: URL

        public init(app: String, usage: UsageReporter.Configuration?, remoteSwitchURL: URL = RemoteSwitch.defaultURL) {
            self.app = app
            self.usage = usage
            self.remoteSwitchURL = remoteSwitchURL
        }
    }

    public private(set) static var shared: UsageTelemetry?

    public let configuration: Configuration
    public let remoteSwitch: RemoteSwitch
    /// Usage events, when the app has an Umami website. Record through the static helpers below, which check the
    /// person's choice first.
    public let usage: UsageReporter?
    /// The kill switch as last read: the cached value at launch, closed when there is none.
    public private(set) var state: RemoteSwitchState
    private var switchHandlers: [@MainActor (RemoteSwitchState) -> Void] = []
    private var consentOffHandlers: [@MainActor () -> Void] = []
    private var observer: NSObjectProtocol?
    private var isSending = false

    private init(configuration: Configuration) {
        self.configuration = configuration
        self.remoteSwitch = RemoteSwitch(app: configuration.app, url: configuration.remoteSwitchURL)
        self.usage = configuration.usage.map { UsageReporter(configuration: $0) }
        self.state = remoteSwitch.cachedState() ?? .closed
    }

    /// Starts usage events once per process. Later calls return the running instance.
    @discardableResult
    public static func start(_ configuration: Configuration) -> UsageTelemetry {
        if let shared { return shared }
        let telemetry = UsageTelemetry(configuration: configuration)
        shared = telemetry
        telemetry.begin()
        return telemetry
    }

    /// True when usage data may be sent now: sharing on and the switch, read within 24 hours, allows it.
    public var isUsageAllowed: Bool {
        TelemetryConsent.isEnabled() && (remoteSwitch.cachedState()?.usage ?? false)
    }

    /// Runs when the person turns sharing off, after the unsent events are deleted; apps delete their own queues here.
    public func onSharingTurnedOff(_ handler: @escaping @MainActor () -> Void) {
        consentOffHandlers.append(handler)
    }

    /// Runs after each read of the kill switch with the state just read.
    public func onSwitchChanged(_ handler: @escaping @MainActor (RemoteSwitchState) -> Void) {
        switchHandlers.append(handler)
    }

    /// Reads the kill switch again and applies it.
    public func refresh() async {
        guard TelemetryConsent.isEnabled() else { return }
        state = await remoteSwitch.refresh()
        switchHandlers.forEach { $0(state) }
    }

    /// Call when the app comes to the foreground: records `active` for the day and sends a due batch.
    public func sceneBecameActive() {
        guard TelemetryConsent.isEnabled() else { return }
        usage?.recordActive()
        Task {
            await refresh()
            await sendUsage()
        }
    }

    private func begin() {
        observer = NotificationCenter.default.addObserver(
            forName: TelemetryConsent.didChange, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { UsageTelemetry.shared?.consentChanged() }
        }
        guard TelemetryConsent.isEnabled() else { return }
        usage?.recordFirstLaunch()
        sceneBecameActive()
    }

    private func sendUsage() async {
        guard let usage, !isSending, isUsageAllowed else { return }
        isSending = true
        await usage.sendDue(allowed: true)
        isSending = false
    }

    private func consentChanged() {
        if TelemetryConsent.isEnabled() {
            Task { await refresh() }
        } else {
            usage?.deleteQueue()
            consentOffHandlers.forEach { $0() }
        }
    }

    // MARK: Recording usage (nothing is recorded while sharing is off)

    private static var recorder: UsageReporter? {
        TelemetryConsent.isEnabled() ? shared?.usage : nil
    }

    /// One use of a main screen (`server_list`), action (`refresh`) or error type (`connection_failed`).
    public static func count(_ kind: UsageReporter.Counted, _ name: String) {
        recorder?.count(kind, name)
    }

    /// A settings choice, reported once a day with its last value.
    public static func setting(_ key: String, _ value: String) {
        recorder?.setting(key, value)
    }

    /// An event reported once a day with the day's last value (`servers`, `setup`).
    public static func daily(_ name: String, _ data: [String: UsageValue]) {
        recorder?.daily(name, data)
    }

    /// One occurrence of an app event from the catalogue.
    public static func event(_ name: String, _ data: [String: UsageValue] = [:]) {
        recorder?.event(name, data)
    }

    /// Unsaid: one round's topic picks, skips and answers as noised vectors over the whole catalogue.
    public static func roundReport(catalogueVersion: String, topics: [Bool], skips: [Bool], answers: [Int]) {
        recorder?.roundReport(catalogueVersion: catalogueVersion, topics: topics, skips: skips, answers: answers)
    }
}
