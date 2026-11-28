// SPDX-License-Identifier: AGPL-3.0-or-later
import CodeSignKit
import Foundation

/// A privately staged, standalone watchOS app with its WidgetKit extension.
public struct StandaloneWatchPayload: Sendable {
    public let app: AppBundle
    public let widget: AppBundle

    public var requiresHealthKit: Bool {
        app.infoPlist["NSHealthShareUsageDescription"] as? String != nil
    }

    public init(at url: URL) throws {
        let manager = FileManager.default
        let root = url.standardizedFileURL
        let plugins = root.appendingPathComponent("PlugIns", isDirectory: true)
        let children = try manager.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil)
        guard root.pathExtension == "app", children.count == 1, let widgetURL = children.first,
              widgetURL.pathExtension == "appex" else {
            throw WatchSupportError.invalid("Нужны самостоятельное watchOS-приложение и одно расширение WidgetKit в папке PlugIns.")
        }
        let app = try Self.readBundle(at: root)
        let widget = try Self.readBundle(at: widgetURL)
        guard app.infoPlist["CFBundlePackageType"] as? String == "APPL",
              app.infoPlist["WKApplication"] as? Bool == true,
              app.infoPlist["WKWatchOnly"] as? Bool == true,
              app.infoPlist["WKCompanionAppBundleIdentifier"] == nil,
              widget.infoPlist["CFBundlePackageType"] as? String == "XPC!",
              let extensionInfo = widget.infoPlist["NSExtension"] as? [String: Any],
              extensionInfo["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension",
              widget.bundleIdentifier.hasPrefix(app.bundleIdentifier + ".") else {
            throw WatchSupportError.invalid("Проверьте тип приложения, расширение WidgetKit и родительский Bundle ID.")
        }
        for path in try manager.subpathsOfDirectory(atPath: root.path) {
            let entry = root.appendingPathComponent(path)
            let values = try entry.resourceValues(forKeys: [.isSymbolicLinkKey])
            let ext = entry.pathExtension.lowercased()
            guard values.isSymbolicLink != true,
                  !(["app", "appex", "xpc", "systemextension"].contains(ext)
                    && entry.standardizedFileURL.path != widgetURL.standardizedFileURL.path) else {
                throw WatchSupportError.invalid("В приложении есть символическая ссылка или дополнительный исполняемый комплект.")
            }
        }
        self.app = app
        self.widget = widget
    }

    private static func readBundle(at url: URL) throws -> AppBundle {
        let raw = try Data(contentsOf: url.appendingPathComponent("Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, id.utf8.count <= 255,
              id.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil,
              info["CFBundleSupportedPlatforms"] as? [String] == ["WatchOS"],
              let name = info["CFBundleExecutable"] as? String, !name.isEmpty, name != ".", name != "..",
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\").union(.controlCharacters)) == nil else {
            throw WatchSupportError.invalid("Проверьте Info.plist и имя исполняемого файла сборки для физических Apple Watch.")
        }
        let binary = url.appendingPathComponent(name)
        let attributes = try binary.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              binary.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().appendingPathComponent(name).path,
              let bundle = AppBundle(fileURL: url), bundle.bundleIdentifier == id else {
            throw WatchSupportError.invalid("Не удалось прочитать исполняемый файл watchOS.")
        }
        let parser = try MachOParser(url: binary)
        guard parser.platformType() == "watchOS", !parser.isEncrypted() else {
            throw WatchSupportError.invalid("Нужна собственная незашифрованная сборка для физических Apple Watch.")
        }
        // An unsigned app declares HealthKit via its usage description; Apple must grant it in the profile.
        let identityKeys: Set<String> = ["application-identifier", "com.apple.developer.team-identifier", "get-task-allow"]
        guard Set(bundle.entitlements.keys).isSubset(of: identityKeys) else {
            throw WatchSupportError.invalid("Этой сборке нужны дополнительные entitlements. Используйте сборку Jarvis со штатными настройками.")
        }
        return bundle
    }

    /// Profiles come from watch-scoped Developer Portal calls in the iPhone service.
    /// The caller discards its staging directory if signing fails partway.
    public func sign(team: Team, identity: KeyStore, watchUDID: String,
                     appProfile: ProvisioningProfile, widgetProfile: ProvisioningProfile) async throws {
        let plans = [(app, appProfile), (widget, widgetProfile)]
        let rootID = appProfile.bundleIdentifier
        if requiresHealthKit, appProfile.entitlements["com.apple.developer.healthkit"] as? Bool != true {
            throw WatchSupportError.invalid("Apple не выдала доступ к HealthKit в профиле приложения. Проверьте выбранную команду разработчика.")
        }
        let childID = rootID + widget.bundleIdentifier.dropFirst(app.bundleIdentifier.count)
        let teamSuffix = "." + team.identifier
        guard [app.bundleIdentifier, app.bundleIdentifier + teamSuffix].contains(rootID),
              [childID, childID + teamSuffix].contains(widgetProfile.bundleIdentifier),
              let cert = identity.certificate.data else {
            throw WatchSupportError.invalid("Для приложения и виджета требуются связанные идентификаторы и действующий сертификат.")
        }
        for (_, profile) in plans {
            try WatchBundleSupport.validate(profile, bundleID: profile.bundleIdentifier, teamID: team.identifier,
                                            udid: watchUDID, allowIOSFamily: true)
            guard profile.creationDate <= Date(), profile.certificates.contains(where: { $0.data == cert }) else {
                throw WatchSupportError.invalid("Профиль Apple не разрешает текущий сертификат SideStore или ещё не действует.")
            }
        }
        for (bundle, profile) in plans where bundle.bundleIdentifier != profile.bundleIdentifier {
            try bundle.updateInfoPlist(with: ["CFBundleIdentifier": profile.bundleIdentifier])
        }
        let prepared = try StandaloneWatchPayload(at: app.fileURL)
        let signedPlans = [(prepared.app, appProfile), (prepared.widget, widgetProfile)]
        guard prepared.app.bundleIdentifier == rootID, prepared.widget.bundleIdentifier == widgetProfile.bundleIdentifier else {
            throw WatchSupportError.invalid("Записанные Bundle ID не совпадают с профилями Apple.")
        }
        try await AppBundleSigner(team: team, keyStore: identity).signApp(
            at: app.fileURL, provisioningProfiles: [appProfile, widgetProfile])
        let verification = SignatureVerifier.verify(url: app.fileURL, deep: true, strict: true)
        guard verification.isValid else {
            throw WatchSupportError.invalid("Проверка подписи Mach-O или целостности ресурсов не прошла.")
        }
        for (bundle, profile) in signedPlans {
            let embedded = try Data(contentsOf: bundle.fileURL.appendingPathComponent("embedded.mobileprovision"))
            let resources = try Data(contentsOf: bundle.fileURL.appendingPathComponent("_CodeSignature/CodeResources"))
            let xml = try MachOParser.entitlements(at: bundle.fileURL)
            let ents = try PropertyListSerialization.propertyList(from: Data(xml.utf8), format: nil) as? [String: Any]
            guard embedded == profile.data, !resources.isEmpty,
                  (!requiresHealthKit || bundle.isExtension || ents?["com.apple.developer.healthkit"] as? Bool == true),
                  let expected = profile.entitlements["application-identifier"] as? String,
                  ents?["application-identifier"] as? String == expected,
                  ents?["com.apple.developer.team-identifier"] as? String == team.identifier else {
                throw WatchSupportError.invalid("Проверка подписанного исполняемого файла и его профиля завершилась ошибкой.")
            }
        }
    }
}
