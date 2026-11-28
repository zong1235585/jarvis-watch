// SPDX-License-Identifier: AGPL-3.0-or-later
#if os(macOS)
import Foundation
import XCTest
import CodeSignKit
@testable import SideSign

final class StandaloneWatchPayloadTests: XCTestCase {
    private let team = Team(identifier: "TESTTEAM00", name: "Offline", type: .free)
    private let udid = "00000000-0000000000000001"

    @discardableResult
    private func run(_ executable: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw WatchSupportError.invalid("\(executable) failed: " + String(decoding: result, as: UTF8.self))
        }
        return result
    }

    private func unpack(at root: URL) throws -> URL {
        guard let archive = ProcessInfo.processInfo.environment["JARVIS_WATCH_TEST_ZIP"] else {
            throw XCTSkip("Provide the unpersonalized Jarvis device build in JARVIS_WATCH_TEST_ZIP.")
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try run("/usr/bin/ditto", ["-x", "-k", archive, root.path])
        return root.appendingPathComponent("Jarvis Watch App.app", isDirectory: true)
    }

    private func makeIdentity(in root: URL) throws -> KeyStore {
        let key = root.appendingPathComponent("fixture.key")
        let cert = root.appendingPathComponent("fixture.crt")
        let p12 = root.appendingPathComponent("fixture.p12")
        let config = root.appendingPathComponent("fixture.cnf")
        try """
        [req]
        distinguished_name = dn
        x509_extensions = usage
        prompt = no
        [dn]
        CN = Offline Jarvis Signing Test
        OU = \(team.identifier)
        [usage]
        basicConstraints = critical,CA:FALSE
        keyUsage = critical,digitalSignature
        extendedKeyUsage = critical,codeSigning
        """.write(to: config, atomically: true, encoding: .utf8)
        try run("/usr/bin/openssl", ["req", "-x509", "-newkey", "rsa:2048", "-sha256", "-nodes", "-days", "1",
                                    "-config", config.path, "-keyout", key.path, "-out", cert.path])
        try run("/usr/bin/openssl", ["pkcs12", "-export", "-inkey", key.path, "-in", cert.path,
                                    "-out", p12.path, "-passout", "pass:fixture"])
        return try KeyStore(p12Data: Data(contentsOf: p12), password: "fixture")
    }

    private func profile(_ id: String, allowedCertificates: [Data], healthKit: Bool = false) throws -> ProvisioningProfile {
        // Offline parser fixture, never used by the production portal transport.
        var permissions: [String: Any] = ["application-identifier": team.identifier + "." + id,
            "get-task-allow": true, "com.apple.developer.team-identifier": team.identifier]
        if healthKit { permissions["com.apple.developer.healthkit"] = true }
        let values: [String: Any] = [
            "Name": "Offline fixture", "UUID": UUID().uuidString, "Platform": ["iOS"],
            "TeamIdentifier": [team.identifier], "TeamName": "Offline", "CreationDate": Date(),
            "ExpirationDate": Date().addingTimeInterval(3600), "ProvisionedDevices": [udid],
            "DeveloperCertificates": allowedCertificates, "Entitlements": permissions,
        ]
        let xml = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        return try ProvisioningProfile(data: Data("offline-parser-fixture".utf8) + xml)
    }

    func testBothArchitecturesAndWidgetAreSignedWithTheirOwnProfiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try unpack(at: root)
        let resource = url.appendingPathComponent("JarvisPrivate.plist")
        let contents = Data("fixture for a resource that must be sealed".utf8)
        try contents.write(to: resource)
        let initialApp = try XCTUnwrap(AppBundle(fileURL: url))
        try initialApp.updateInfoPlist(with: ["NSHealthShareUsageDescription": "Read selected activity metrics."])
        let payload = try StandaloneWatchPayload(at: url)
        let identity = try makeIdentity(in: root)
        let cert = try XCTUnwrap(identity.certificate.data)
        let appID = payload.app.bundleIdentifier + "." + team.identifier
        let widgetID = try WatchBundleSupport.identifier(payload.widget.bundleIdentifier, from: payload.app.bundleIdentifier, to: appID)
        let appProfile = try profile(appID, allowedCertificates: [cert], healthKit: true)
        let widgetProfile = try profile(widgetID, allowedCertificates: [cert])
        let unauthorized = try profile(widgetID, allowedCertificates: [])
        let missingHealth = try profile(appID, allowedCertificates: [cert])
        do {
            try await payload.sign(team: team, identity: identity, watchUDID: udid, appProfile: missingHealth, widgetProfile: widgetProfile)
            XCTFail("Accepted a HealthKit app without a HealthKit grant.")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathComponent("embedded.mobileprovision").path))
        }
        do {
            try await payload.sign(team: team, identity: identity, watchUDID: udid, appProfile: appProfile, widgetProfile: unauthorized)
            XCTFail("Signing accepted a widget profile without the selected certificate.")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathComponent("embedded.mobileprovision").path))
        }
        try await payload.sign(team: team, identity: identity, watchUDID: udid, appProfile: appProfile, widgetProfile: widgetProfile)
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "--all-architectures", url.path])
        for (bundle, expected) in [(payload.app, appProfile), (payload.widget, widgetProfile)] {
            XCTAssertEqual(try Data(contentsOf: bundle.fileURL.appendingPathComponent("embedded.mobileprovision")), expected.data)
            let exe = try XCTUnwrap(bundle.infoPlist["CFBundleExecutable"] as? String)
            let archs = try run("/usr/bin/lipo", ["-archs", bundle.fileURL.appendingPathComponent(exe).path])
            let names = Set(String(decoding: archs, as: UTF8.self).split(whereSeparator: { $0.isWhitespace }).map(String.init))
            XCTAssertEqual(names, Set(["arm64", "arm64_32"]))
            for arch in names {
                let raw = try run("/usr/bin/codesign", ["--display", "--arch", arch, "--entitlements", "-", "--xml", bundle.fileURL.path])
                let result = String(decoding: raw, as: UTF8.self)
                let begin = try XCTUnwrap(result.range(of: "<?xml")?.lowerBound)
                let end = try XCTUnwrap(result.range(of: "</plist>")?.upperBound)
                let ents = try PropertyListSerialization.propertyList(from: Data(result[begin..<end].utf8), format: nil) as? [String: Any]
                XCTAssertEqual(ents?["application-identifier"] as? String, team.identifier + "." + expected.bundleIdentifier)
                XCTAssertEqual(ents?["com.apple.developer.healthkit"] as? Bool, bundle.isExtension ? nil : true)
            }
        }
        XCTAssertEqual(try Data(contentsOf: resource), contents)
        try Data("modified".utf8).write(to: resource)
        XCTAssertThrowsError(try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "--all-architectures", url.path]))
    }

    func testRejectsExtraAppAndUnsafeExecutableBeforeSigning() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try unpack(at: root)
        let nested = url.appendingPathComponent("Nested.app")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        XCTAssertThrowsError(try StandaloneWatchPayload(at: url))
        try FileManager.default.removeItem(at: nested)
        let app = try XCTUnwrap(AppBundle(fileURL: url))
        try app.updateInfoPlist(with: ["CFBundleExecutable": "../outside"])
        XCTAssertThrowsError(try StandaloneWatchPayload(at: url))
    }
}
#endif
