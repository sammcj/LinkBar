import Foundation
import Testing

@testable import LinkBarUpdater

@MainActor
@Suite struct LinkBarUpdaterTests {
    private static let token = "Tq3x9-_abcdefghijklmnopqrstuvwxyz0123456789"
    private static let feedURL = "https://example.com/appcast.xml"

    /// Not started, so no update check is scheduled or sent.
    private func updater(
        _ fixture: BundleFixture, tokens: MemoryTokenStore, cooldown: Duration = .seconds(60)
    ) -> LinkBarUpdater {
        LinkBarUpdater(bundle: fixture.bundle, startingUpdater: false, tokens: tokens, checkCooldown: cooldown)
    }

    @Test func onlyAnHTTPSFeedEnablesUpdates() {
        #expect(!LinkBarUpdater.isEnabled(feedURL: ""))
        #expect(!LinkBarUpdater.isEnabled(feedURL: "http://example.com/appcast.xml"))
        #expect(!LinkBarUpdater.isEnabled(feedURL: "not a url"))
        #expect(LinkBarUpdater.isEnabled(feedURL: Self.feedURL))
    }

    @Test func aBuildWithoutAFeedCreatesNoUpdaterAndNeverReadsTheKey() throws {
        let tokens = MemoryTokenStore(token: Self.token)
        let fixture = try BundleFixture(feedURL: "")
        let updater = LinkBarUpdater(bundle: fixture.bundle, tokens: tokens)
        #expect(!updater.hasFeed)
        #expect(!updater.isEnabled)
        #expect(updater.requestHeaders == nil)
        #expect(tokens.reads == 0)
        updater.automaticallyChecksForUpdates = true
        #expect(!updater.automaticallyChecksForUpdates)
    }

    /// Sparkle reads defaults before Info.plist, so same-user code could otherwise send the key to its own host.
    @Test func theBundleFeedURLWinsOverUserDefaultsWhichAreCleared() throws {
        let hostile = "https://attacker.invalid/appcast.xml"
        let fixture = try BundleFixture(feedURL: Self.feedURL)
        let defaults = try #require(UserDefaults(suiteName: fixture.identifier))
        defaults.set(hostile, forKey: "SUFeedURL")

        let updater = updater(fixture, tokens: MemoryTokenStore(token: Self.token))
        #expect(defaults.string(forKey: "SUFeedURL") == nil)
        #expect(updater.checkedFeedURL?.absoluteString == Self.feedURL)

        // A write after launch stays in defaults until the next one, and still changes nothing.
        defaults.set(hostile, forKey: "SUFeedURL")
        #expect(updater.checkedFeedURL?.absoluteString == Self.feedURL)
    }

    @Test func aFeedWithoutAKeyAllowsNoCheck() throws {
        let fixture = try BundleFixture(feedURL: Self.feedURL)
        let updater = updater(fixture, tokens: MemoryTokenStore())
        #expect(updater.hasFeed)
        #expect(!updater.hasToken)
        #expect(!updater.isEnabled)
        #expect(!updater.allowsChecks)
        #expect(!updater.canCheckNow)
        #expect(!updater.beginCheck())
        #expect(updater.requestHeaders == nil)
    }

    @Test func savingAKeySendsABearerHeaderAndRemovingItStopsChecks() throws {
        let fixture = try BundleFixture(feedURL: Self.feedURL)
        let tokens = MemoryTokenStore()
        let updater = updater(fixture, tokens: tokens)

        try updater.saveToken("  \(Self.token)\n")
        #expect(tokens.token == Self.token)
        #expect(updater.isEnabled)
        #expect(updater.allowsChecks)
        #expect(updater.requestHeaders == ["Authorization": "Bearer \(Self.token)"])
        let defaults = UserDefaults(suiteName: fixture.identifier)?.dictionaryRepresentation() ?? [:]
        #expect(!defaults.values.contains { "\($0)".contains(Self.token) }, "the key is not in defaults")

        try updater.removeToken()
        #expect(tokens.token == nil)
        #expect(!updater.isEnabled)
        #expect(!updater.allowsChecks)
        #expect(updater.requestHeaders == nil)
    }

    @Test(arguments: ["", "short", String(repeating: "A", count: 42) + "=", String(repeating: "é", count: 43)])
    func aMalformedKeyIsRefusedAndNotStored(pasted: String) throws {
        let fixture = try BundleFixture(feedURL: Self.feedURL)
        let tokens = MemoryTokenStore()
        let updater = updater(fixture, tokens: tokens)
        #expect(throws: UpdateTokenError.malformed) { try updater.saveToken(pasted) }
        #expect(tokens.token == nil)
        #expect(!updater.hasToken)
    }

    @Test func aManualCheckIsRefusedUntilTheCooldownEnds() async throws {
        let fixture = try BundleFixture(feedURL: Self.feedURL)
        let updater = updater(fixture, tokens: MemoryTokenStore(token: Self.token), cooldown: .milliseconds(50))

        #expect(updater.canCheckNow)
        // beginCheck rather than checkForUpdates, which would open Sparkle's window.
        #expect(updater.beginCheck())
        #expect(!updater.canCheckNow)
        #expect(!updater.beginCheck(), "a second check inside the cooldown is refused")
        let deadline = ContinuousClock.now + .seconds(5)
        while !updater.canCheckNow, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(updater.canCheckNow)
    }

    /// Showing an update a scheduled check already found sends no request, so it is allowed inside the cooldown
    /// and starts none.
    @Test func aFoundUpdateCanBeShownInsideTheCooldown() throws {
        let fixture = try BundleFixture(feedURL: Self.feedURL)
        let updater = updater(fixture, tokens: MemoryTokenStore(token: Self.token))
        #expect(updater.beginCheck())
        #expect(!updater.canCheckNow)

        updater.delegate.availableVersion = "2.0"
        #expect(updater.availableVersion == "2.0")
        #expect(updater.canCheckNow)
        #expect(updater.beginCheck())

        updater.delegate.standardUserDriverWillFinishUpdateSession()
        #expect(updater.availableVersion == nil)
        #expect(!updater.canCheckNow, "the cooldown from the first check still applies")
    }

    @Test func aFoundUpdateStartsNoCooldown() throws {
        let fixture = try BundleFixture(feedURL: Self.feedURL)
        let updater = updater(fixture, tokens: MemoryTokenStore(token: Self.token))
        updater.delegate.availableVersion = "2.0"
        #expect(updater.beginCheck())
        updater.delegate.standardUserDriverWillFinishUpdateSession()
        #expect(updater.canCheckNow)
    }

    @Test func aStoredKeyTurnsChecksOnAtLaunchAndTheAutomaticSettingRoundTrips() throws {
        let fixture = try BundleFixture(feedURL: Self.feedURL)
        let updater = updater(fixture, tokens: MemoryTokenStore(token: Self.token))
        #expect(updater.isEnabled)
        #expect(updater.requestHeaders == ["Authorization": "Bearer \(Self.token)"])
        updater.automaticallyChecksForUpdates = false
        #expect(!updater.automaticallyChecksForUpdates)
        updater.automaticallyChecksForUpdates = true
        #expect(updater.automaticallyChecksForUpdates)
        // Sparkle keeps the value in the host bundle's defaults.
        let stored = UserDefaults(suiteName: fixture.identifier)?.object(forKey: "SUEnableAutomaticChecks") as? Bool
        #expect(stored == true)
    }
}

/// Keeps the key in memory, so no test reaches the Keychain.
private final class MemoryTokenStore: UpdateTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    private var readCount = 0

    init(token: String? = nil) {
        stored = token
    }

    var token: String? {
        lock.withLock { stored }
    }

    var reads: Int {
        lock.withLock { readCount }
    }

    func read() -> String? {
        lock.withLock {
            readCount += 1
            return stored
        }
    }

    func write(_ token: String) throws {
        lock.withLock { stored = token }
    }

    func delete() throws {
        lock.withLock { stored = nil }
    }
}

/// A throwaway app bundle with its own identifier, so Sparkle's defaults land in a domain the fixture removes
/// when the test lets go of it.
private final class BundleFixture {
    let directory: URL
    let identifier = "net.smcleod.linkbar.test.\(UUID().uuidString.prefix(8))"
    let bundle: Bundle

    init(feedURL: String) throws {
        directory = FileManager.default.temporaryDirectory.appending(
            path: "lb-\(UUID().uuidString.prefix(8)).app")
        let contents = directory.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": identifier,
            "CFBundleName": "LinkBarTest",
            "CFBundleVersion": "1",
            "CFBundleShortVersionString": "1.0",
            "SUFeedURL": feedURL,
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        bundle = try #require(Bundle(url: directory))
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: identifier)
        try? FileManager.default.removeItem(at: directory)
    }
}
