// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import SideSign
import UIKit

enum StandaloneWatchSigner {
    @MainActor
    static func sign(appAt url: URL, watchUDID: String, presenting _: UIViewController,
                     completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        Task {
            do {
                try await signApp(at: url, watchUDID: watchUDID)
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
    }

    private static func signApp(at url: URL, watchUDID: String) async throws {
        let udid = try WatchBundleSupport.validateUDID(watchUDID)
        let payload = try StandaloneWatchPayload(at: url)
        guard let identity = try CertificateManager.shared.loadActiveCertificate()?.certificate else {
            throw WatchSupportError.invalid("В SideStore нет активного сертификата с закрытым ключом. Проверьте учётную запись в настройках SideStore.")
        }
        let now = Date()
        guard identity.x509.creationDate <= now, identity.x509.expiryDate > now else {
            throw WatchSupportError.invalid("Активный сертификат SideStore не действует. Проверьте его срок в настройках.")
        }
        let session = try await AuthManager.shared.getAuthenticatedSession()
        let team = try await AuthManager.shared.getAuthenticatedTeam()
        try await ALTAppleAPI.shared.registerWatch(name: "Apple Watch", udid: udid, team: team, session: session)

        func profile(for preferredID: String, name: String, healthKit: Bool = false) async throws -> ALTProvisioningProfile {
            // Remember a confirmed collision so future renewals preserve the installed identity.
            let preference = "StandaloneWatchIDFallback." + team.identifier + "." + preferredID
            let fallbackID = preferredID + "." + team.identifier
            func fetch(_ id: String) async throws -> ALTProvisioningProfile {
                let value = try await ALTAppleAPI.shared.watchProfile(bundleID: id, name: name, team: team,
                                                                      session: session, distinguishIDConflict: true, healthKit: healthKit)
                try WatchBundleSupport.validate(value, bundleID: id, teamID: team.identifier, udid: udid, allowIOSFamily: true)
                return value
            }
            if !UserDefaults.standard.bool(forKey: preference) {
                do {
                    return try await fetch(preferredID)
                } catch DeveloperPortalError.bundleIdentifierUnavailable {
                    guard !preferredID.hasSuffix("." + team.identifier), fallbackID.utf8.count <= 255 else {
                        throw WatchSupportError.invalid("Bundle ID недоступен для выбранной команды Apple.")
                    }
                }
            }
            let value = try await fetch(fallbackID)
            UserDefaults.standard.set(true, forKey: preference)
            return value
        }

        let root = try await profile(for: payload.app.bundleIdentifier, name: "Jarvis Watch App",
                                     healthKit: payload.requiresHealthKit)
        let widgetID = try WatchBundleSupport.identifier(payload.widget.bundleIdentifier,
                                                         from: payload.app.bundleIdentifier, to: root.bundleIdentifier)
        let widget = try await profile(for: widgetID, name: "Jarvis Watch Widget")
        try await payload.sign(team: team, identity: identity, watchUDID: udid, appProfile: root, widgetProfile: widget)
    }
}
