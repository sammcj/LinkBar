// Update channel check for a release, run by `make release` before anything is tagged or uploaded.
// Usage: swift scripts/verify-appcast.swift <LinkBar.app Info.plist> [appcast.xml [current archive name]]
//
// SUFeedURL must be empty (updater hidden) or https. With an appcast, every enclosure's archive (looked up by file
// name next to the appcast) must verify against the app's SUPublicEDKey with Ed25519, match its length, and stop
// verifying once one byte is flipped. Prints one ok or FAIL line per check and exits 1 on any failure.
// Given the current archive's name, older enclosures whose archives are no longer beside the appcast are skipped:
// they were verified when they were released. An appcast without the current archive's enclosure fails under
// APPCAST_REQUIRED (`make release`). With a feed, every enclosure and release notes URL must be https on the feed's
// host, the plist must require a signed feed with no recovery window, and the appcast naming the current archive must
// carry a feed signature that verifies, since a build requiring one refuses any other.
import CryptoKit
import Foundation

var failures = 0
func ok(_ message: String) {
    print("  ok: \(message)")
}

func fail(_ message: String) {
    print("  FAIL: \(message)")
    failures += 1
}

let args = CommandLine.arguments.dropFirst()
guard let plistPath = args.first, args.count <= 3 else {
    FileHandle.standardError.write(
        Data("usage: verify-appcast.swift <Info.plist> [appcast.xml [current archive name]]\n".utf8))
    exit(2)
}

guard let info = NSDictionary(contentsOfFile: plistPath) else {
    fail("cannot read \(plistPath)")
    exit(1)
}

let feed = info["SUFeedURL"] as? String ?? ""
if feed.isEmpty {
    ok("SUFeedURL empty: updater hidden")
} else if let url = URL(string: feed), url.scheme == "https", let host = url.host, !host.isEmpty {
    ok("SUFeedURL is https: \(feed)")
} else {
    fail("SUFeedURL '\(feed)' is not an https URL")
}

if !feed.isEmpty {
    let before = failures
    for key in ["SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction"] where info[key] as? Bool != true {
        fail("\(key) must be true in a build with a feed")
    }
    if info["SUSignedFeedFailureExpirationInterval"] as? Int != 0 {
        fail("SUSignedFeedFailureExpirationInterval must be 0 in a build with a feed")
    }
    if failures == before { ok("feed signature required, archives checked before extraction") }
}

let publicKey: Curve25519.Signing.PublicKey?
if let base64 = info["SUPublicEDKey"] as? String, let raw = Data(base64Encoded: base64),
   let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
{
    publicKey = key
} else {
    publicKey = nil
    fail("SUPublicEDKey missing or not a base64 Ed25519 public key")
}

/// Sparkle sends the beta access token (`httpHeaders`) to every URL it fetches from the appcast, so each one must be
/// https on the feed's host.
func checkHosts(_ document: XMLDocument, feedHost: String) {
    let enclosureURLs = (try? document.nodes(forXPath: "//enclosure/@url")) ?? []
    let notesLinks = (try? document.nodes(
        forXPath: "//*[local-name()='releaseNotesLink' or local-name()='fullReleaseNotesLink']")) ?? []
    let urls = (enclosureURLs + notesLinks).compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
    let foreign = urls.filter { URL(string: $0).map { $0.scheme != "https" || $0.host != feedHost } ?? true }
    for url in foreign {
        fail("appcast URL '\(url)' is not https on the feed host \(feedHost)")
    }
    if foreign.isEmpty { ok("every appcast URL is https on \(feedHost)") }
}

/// Reads the block `generate_appcast` appends as Sparkle's `SPUExtractAppcastContent` does: the last block in the file,
/// with everything before it as the signed content.
func checkFeedSignature(_ appcastURL: URL, key: Curve25519.Signing.PublicKey) {
    let name = appcastURL.lastPathComponent
    guard let data = try? Data(contentsOf: appcastURL),
          let start = data.range(of: Data("<!-- sparkle-signatures:\n".utf8), options: .backwards),
          let end = data.range(of: Data("-->".utf8), in: start.upperBound..<data.endIndex),
          let block = String(bytes: data[start.upperBound..<end.lowerBound], encoding: .utf8)
    else {
        fail("\(name) has no feed signature")
        return
    }
    func field(_ label: String) -> String? {
        block.split(separator: "\n").first { $0.hasPrefix(label) }?
            .dropFirst(label.count).trimmingCharacters(in: .whitespaces)
    }
    var content = data.subdata(in: data.startIndex..<start.lowerBound)
    guard let signatureText = field("edSignature:"), let signature = Data(base64Encoded: signatureText) else {
        fail("\(name) has no feed signature")
        return
    }
    guard let length = field("length:"), length == String(content.count) else {
        fail("\(name): length \(field("length:") ?? "missing") in feed signature, content is \(content.count) bytes")
        return
    }
    guard key.isValidSignature(signature, for: content) else {
        fail("\(name): feed signature does not verify against SUPublicEDKey")
        return
    }
    content[content.count / 2] ^= 0x01
    if key.isValidSignature(signature, for: content) {
        fail("\(name): feed signature still verifies after a one-byte change")
    } else {
        ok("\(name): feed signature verifies, one-byte modified copy rejected")
    }
}

func checkAppcast(_ appcastPath: String, key: Curve25519.Signing.PublicKey, current: String?) {
    let appcastURL = URL(fileURLWithPath: appcastPath)
    guard let document = try? XMLDocument(contentsOf: appcastURL, options: []) else {
        fail("cannot parse \(appcastPath)")
        return
    }
    let enclosures = (try? document.nodes(forXPath: "//enclosure")) as? [XMLElement] ?? []
    if enclosures.isEmpty { fail("\(appcastURL.lastPathComponent) has no enclosures") }
    if let feedHost = URL(string: feed)?.host { checkHosts(document, feedHost: feedHost) }
    func archiveName(_ enclosure: XMLElement) -> String {
        URL(string: enclosure.attribute(forName: "url")?.stringValue ?? "")?.lastPathComponent ?? ""
    }
    if let current, !enclosures.isEmpty, !enclosures.contains(where: { archiveName($0) == current }) {
        // `make release` (APPCAST_REQUIRED) has just added the current DMG, so a missing enclosure is a failure there.
        // Without it the appcast is taken to be the last release's.
        if ProcessInfo.processInfo.environment["APPCAST_REQUIRED", default: ""].isEmpty {
            print("  skipped appcast: no enclosure for \(current), the appcast is from an earlier release")
        } else {
            fail("\(appcastURL.lastPathComponent) has no enclosure for \(current)")
        }
        return
    }
    if !feed.isEmpty { checkFeedSignature(appcastURL, key: key) }
    for enclosure in enclosures {
        let name = archiveName(enclosure)
        guard !name.isEmpty else {
            fail("enclosure url '\(enclosure.attribute(forName: "url")?.stringValue ?? "")' has no file name")
            continue
        }
        let archive = appcastURL.deletingLastPathComponent().appendingPathComponent(name)
        if current != nil, name != current, !FileManager.default.fileExists(atPath: archive.path) {
            print("  skipped: \(name): older archive not beside the appcast")
            continue
        }
        guard let signatureText = enclosure.attribute(forName: "sparkle:edSignature")?.stringValue,
              let signature = Data(base64Encoded: signatureText)
        else {
            fail("\(name): no sparkle:edSignature")
            continue
        }
        guard var data = try? Data(contentsOf: archive), !data.isEmpty else {
            fail("\(name): archive not found at \(archive.path)")
            continue
        }
        if let length = enclosure.attribute(forName: "length")?.stringValue, length != String(data.count) {
            fail("\(name): length \(length) in appcast, archive is \(data.count) bytes")
        }
        guard key.isValidSignature(signature, for: data) else {
            fail("\(name): EdDSA signature does not verify against SUPublicEDKey")
            continue
        }
        // A verifier that accepts anything would pass the line above; a flipped byte must be rejected.
        data[data.count / 2] ^= 0x01
        if key.isValidSignature(signature, for: data) {
            fail("\(name): signature still verifies after a one-byte change")
        } else {
            ok("\(name): EdDSA signature verifies, one-byte modified copy rejected")
        }
    }
}

let argList = Array(args)
if argList.count >= 2, let publicKey {
    checkAppcast(argList[1], key: publicKey, current: argList.count == 3 ? argList[2] : nil)
}

exit(failures > 0 ? 1 : 0)
