import AppKit
import Observation
import Sparkle

/// Sparkle updates from the gated update service (see RELEASING.md).
///
/// Only `make release` stamps `SUFeedURL` into the bundle. Other builds have none: the updater is then never
/// created, no check runs and the app hides every update control, so a local build cannot replace itself with a
/// release. The service only answers requests carrying a registered access key. Until the user saves one, the
/// updater refuses every check, so no request is sent.
@MainActor
@Observable
public final class LinkBarUpdater {
    /// The ellipsis is right because it opens Sparkle's dialog.
    public static let checkForUpdatesTitle = "Check for Updates…"

    /// A feed is built in, so Settings shows the key field.
    public let hasFeed: Bool
    /// A key is stored, so checks run and the check controls show.
    public private(set) var hasToken: Bool
    /// A manual check ran within `checkCooldown`. The update service allows 2 feed requests per key per 60 s, so
    /// one manual check per 60 s leaves room for the scheduled one.
    public private(set) var isCoolingDown = false
    /// The version a scheduled check found and has not shown yet. LinkBar has no Dock icon, so Sparkle's window
    /// would open behind other apps or at login. The app shows this in its own window until the user asks.
    public var availableVersion: String? { delegate.availableVersion }

    @ObservationIgnored private let checkCooldown: Duration
    @ObservationIgnored private let tokens: any UpdateTokenStore
    let delegate: UpdaterDelegate
    @ObservationIgnored private let updater: SPUUpdater?
    @ObservationIgnored private var isStarted = false
    /// Sparkle refused to start, so the check controls are hidden.
    @ObservationIgnored private var startFailed = false

    /// `startingUpdater` is false only in tests, which need an updater that never schedules a check. `tokens` has no
    /// default so a test cannot reach the Keychain by leaving it out.
    public init(
        bundle: Bundle = .main,
        startingUpdater: Bool = true,
        tokens: any UpdateTokenStore,
        checkCooldown: Duration = .seconds(60)
    ) {
        let feedURL = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        hasFeed = Self.isEnabled(feedURL: feedURL)
        self.tokens = tokens
        self.checkCooldown = checkCooldown
        // Without a feed the key is never used, so the Keychain is not read.
        let token = hasFeed ? tokens.read() : nil
        hasToken = token != nil
        delegate = UpdaterDelegate(mayCheck: token != nil, feedURL: feedURL)
        guard hasFeed else {
            updater = nil
            return
        }
        let updater = SPUUpdater(
            hostBundle: bundle,
            applicationBundle: bundle,
            userDriver: SPUStandardUserDriver(hostBundle: bundle, delegate: delegate),
            delegate: delegate)
        // Sparkle reads SUFeedURL from user defaults before Info.plist, and the key goes to whatever feed it finds.
        // The delegate's URL wins over both, so this only removes a stale value.
        _ = updater.clearFeedURLFromUserDefaults()
        updater.httpHeaders = Self.headers(for: token)
        if startingUpdater {
            // A failed start leaves update checks off. Sparkle has already logged why.
            isStarted = (try? updater.start()) != nil
            startFailed = !isStarted
        }
        self.updater = updater
    }

    /// The menu item and the Settings check controls show.
    public var isEnabled: Bool {
        hasFeed && hasToken && !startFailed
    }

    /// A found update is waiting to be shown, which sends no request, so the cooldown does not apply to it.
    public var canCheckNow: Bool {
        isEnabled && (!isCoolingDown || availableVersion != nil)
    }

    /// Checks the feed, or brings forward the update a scheduled check already found.
    public func checkForUpdates() {
        guard beginCheck() else { return }
        updater?.checkForUpdates()
    }

    /// Starts the cooldown when a request will be sent. False when a manual check is not allowed now.
    func beginCheck() -> Bool {
        guard canCheckNow else { return false }
        if availableVersion == nil { startCooldown() }
        return true
    }

    private func startCooldown() {
        isCoolingDown = true
        Task { [checkCooldown] in
            try? await Task.sleep(for: checkCooldown)
            isCoolingDown = false
        }
    }

    /// Sparkle's own setting, stored in Sparkle's user defaults, so LinkBar keeps no copy.
    /// Always false, and ignored when set, without a feed.
    public var automaticallyChecksForUpdates: Bool {
        get { updater?.automaticallyChecksForUpdates ?? false }
        set { updater?.automaticallyChecksForUpdates = newValue }
    }

    /// Stores a pasted key and turns checks on. Surrounding whitespace from the paste is dropped.
    public func saveToken(_ pasted: String) throws {
        let token = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isWellFormed(token: token) else { throw UpdateTokenError.malformed }
        try tokens.write(token)
        apply(token)
    }

    public func removeToken() throws {
        try tokens.delete()
        apply(nil)
    }

    private func apply(_ token: String?) {
        updater?.httpHeaders = Self.headers(for: token)
        delegate.mayCheck = token != nil
        let isNewToken = token != nil && !hasToken
        hasToken = token != nil
        // The launch check was refused for want of a key, and Sparkle would otherwise wait out its daily interval
        // before trying again. It counts against the service's rate limit, so it starts the cooldown too.
        if isNewToken, isStarted, !isCoolingDown, updater?.automaticallyChecksForUpdates == true {
            updater?.checkForUpdatesInBackground()
            startCooldown()
        }
    }

    /// Sparkle sends these on appcast, release notes and download requests (`SPUUpdater.httpHeaders`).
    var requestHeaders: [String: String]? {
        updater?.httpHeaders
    }

    var allowsChecks: Bool {
        delegate.mayCheck
    }

    /// The URL Sparkle would fetch the appcast from.
    var checkedFeedURL: URL? {
        updater?.feedURL
    }

    static func headers(for token: String?) -> [String: String]? {
        token.map { ["Authorization": "Bearer \($0)"] }
    }

    /// 32 random bytes as base64url without padding, as `scripts/beta-token.sh` makes and the Worker accepts.
    static func isWellFormed(token: String) -> Bool {
        token.count == 43
            && token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    static func isEnabled(feedURL: String) -> Bool {
        URL(string: feedURL)?.scheme == "https"
    }
}

public enum UpdateTokenError: Error, LocalizedError {
    case malformed

    public var errorDescription: String? {
        "That is not an update access key. Paste the 43-character key you were sent."
    }
}

/// Sparkle calls both delegates on the main thread. Only the updater's protocol says so, which is why the user
/// driver's conformance is checked at run time.
@MainActor
@Observable
final class UpdaterDelegate: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    /// False without a key: the update service would answer 401, so no request is made.
    @ObservationIgnored var mayCheck: Bool
    @ObservationIgnored private let feedURL: String
    var availableVersion: String?

    init(mayCheck: Bool, feedURL: String) {
        self.mayCheck = mayCheck
        self.feedURL = feedURL
    }

    func feedURLString(for _: SPUUpdater) -> String? {
        feedURL
    }

    func updater(_: SPUUpdater, mayPerform _: SPUUpdateCheck) throws {
        guard mayCheck else {
            throw NSError(
                domain: "net.smcleod.linkbar.updater",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey: "Save an update access key in Settings to check for updates."
                ])
        }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// A scheduled check never opens Sparkle's window by itself: LinkBar often starts at login, and the window of
    /// an app with no Dock icon opens behind the others. The app shows the version instead.
    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _: SUAppcastItem, andInImmediateFocus _: Bool
    ) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state _: SPUUserUpdateState
    ) {
        if handleShowingUpdate {
            // The user asked. An app with no Dock icon is not in front, so its window would open behind.
            NSApplication.shared.activate()
        } else {
            availableVersion = update.displayVersionString
        }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate _: SUAppcastItem) {
        availableVersion = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        availableVersion = nil
    }
}
