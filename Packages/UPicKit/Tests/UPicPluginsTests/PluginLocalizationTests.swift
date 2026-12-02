import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

private struct LocalizationPackageFixture {
    let root: URL
    let source: URL
    let catalog: PluginCatalog

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicPluginLocalization-\(UUID())")
        source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("locales"), withIntermediateDirectories: true)
        try Data("function prepareUpload() { throw new Error('fixture must not upload'); }".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
    }

    var manifest: PluginManifest {
        PluginManifest(id: "test.plugin-localization", name: "Inline", sdkVersion: 2,
            publisher: "Fixture", description: "Inline description", fields: [
                PluginField(id: "mode", label: "Mode", type: .choice, defaultValue: "original", help: "Inline help",
                    options: [.init(value: "original", label: "Original")])
            ], requiredCapabilities: ["metadata.localization"], defaultLocale: "en",
            localizations: ["en": "locales/en.json"])
    }

    func write(_ manifest: PluginManifest? = nil, catalog: [String: String] = ["plugin.name": "Owned Display Name"]) throws {
        try JSONEncoder().encode(manifest ?? self.manifest).write(to: source.appendingPathComponent("manifest.json"))
        try JSONEncoder().encode(catalog).write(to: source.appendingPathComponent("locales/en.json"))
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
}

struct PluginCatalogLocalizationTests {
    @Test func nativeDeclarationValidationAgreesWithSharedAuthoringFixtures() throws {
        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let fixtures = try #require(JSONSerialization.jsonObject(with: Data(contentsOf:
            repository.appendingPathComponent("PluginSDK/tests/fixtures/localization-manifests.json"))) as? [[String: Any]])
        #expect(fixtures.count == 36)
        for fixture in fixtures {
            let name = try #require(fixture["name"] as? String)
            var object: [String: Any] = ["id": "test.shared-localization", "name": "Fixture", "version": "1.0.0",
                "publisher": "Fixture", "description": "", "entry": "plugin.js", "allowedHosts": [], "endpointFields": [], "fields": []]
            for key in ["sdkVersion", "requiredCapabilities", "defaultLocale", "localizations"] {
                if let value = fixture[key] { object[key] = value }
            }
            let bytes = try JSONSerialization.data(withJSONObject: object)
            if fixture["valid"] as? Bool == true {
                let manifest = try JSONDecoder().decode(PluginManifest.self, from: bytes)
                try PackageValidation.manifest(manifest)
                #expect(try JSONDecoder().decode(PluginManifest.self, from: JSONEncoder().encode(manifest)) == manifest, "\(name)")
            } else {
                #expect(throws: (any Error).self, "\(name)") {
                    try PackageValidation.manifest(JSONDecoder().decode(PluginManifest.self, from: bytes))
                }
            }
        }
    }

    @Test func emptyOwnedCatalogRetainsInlineCopyWithoutInventingValues() async throws {
        let fixture = try LocalizationPackageFixture(); defer { fixture.clean() }
        try fixture.write(catalog: [:])
        let installed = try await fixture.catalog.install(from: fixture.source)
        #expect(installed.localizationCatalogs["en"] == [:])
        #expect(installed.localizedManifest(preferredLanguages: ["en-US"]) == fixture.manifest)
    }

    @Test func installAndReloadKeepCatalogSnapshotsAndRawConfigurationStable() async throws {
        let fixture = try LocalizationPackageFixture(); defer { fixture.clean() }
        let translations = ["plugin.name": "Owned Display Name", "plugin.description": "100% %@ {url}",
            "fields.mode.label": "Translated Mode", "fields.mode.help": "", "fields.mode.options.original.label": "Keep Original"]
        try fixture.write(catalog: translations)
        let installed = try await fixture.catalog.install(from: fixture.source, trust: true)
        #expect(installed.manifest == fixture.manifest)
        #expect(installed.localizationCatalogs["en"] == translations)
        #expect(installed.localizedManifest(preferredLanguages: ["en-US"]).name == "Owned Display Name")
        #expect(installed.localizedManifest(preferredLanguages: ["en-US"]).description == "100% %@ {url}")
        #expect(installed.manifest.fields[0].defaultValue == "original")
        let reloadedCatalog = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("installed"))
        let reloaded = try await reloadedCatalog.package(id: installed.manifest.id)
        #expect(reloaded == installed)
        #expect(try await reloadedCatalog.isTrusted(reloaded))
        try Data(#"{"plugin.name":"Source changed after install"}"#.utf8)
            .write(to: fixture.source.appendingPathComponent("locales/en.json"))
        await #expect(throws: PluginFailure.alreadyInstalled) {
            try await reloadedCatalog.install(from: fixture.source, trust: true)
        }
        #expect(try await reloadedCatalog.package(id: installed.manifest.id) == installed,
                "The installed package must not keep reading a mutable source directory.")
    }

    @Test func changingInstalledCatalogInvalidatesExecutionTrustAndPackageReload() async throws {
        let fixture = try LocalizationPackageFixture(); defer { fixture.clean() }
        try fixture.write()
        let installed = try await fixture.catalog.install(from: fixture.source, trust: true)
        try Data(#"{"plugin.name":"Altered installed text"}"#.utf8)
            .write(to: installed.directory.appendingPathComponent("locales/en.json"))
        #expect(installed.localizedManifest(preferredLanguages: ["en"]).name == "Owned Display Name",
                "An already verified package retains its immutable display snapshot.")
        await #expect(throws: PluginFailure.changedPackage) { try await fixture.catalog.requireExecutionAuthorization(for: installed) }
        await #expect(throws: PluginFailure.changedPackage) { try await fixture.catalog.package(id: installed.manifest.id) }
        #expect(try await fixture.catalog.inventory().issues.count == 1)
    }

    @Test func catalogsRequireProtocolCapabilityAndDeclaredDefaultLanguage() async throws {
        let fixture = try LocalizationPackageFixture(); defer { fixture.clean() }
        let valid = fixture.manifest
        var legacy = valid; legacy.sdkVersion = 1; legacy.requiredCapabilities = nil
        var undeclared = valid; undeclared.requiredCapabilities = nil
        var noDefault = valid; noDefault.defaultLocale = nil
        for manifest in [legacy, undeclared, noDefault] {
            try fixture.write(manifest)
            await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source) }
        }
        #expect(try await fixture.catalog.list().isEmpty)
    }

    @Test func languageAndPathDeclarationsRejectAmbiguousOrUnsafeResources() throws {
        let fixture = try LocalizationPackageFixture(); defer { fixture.clean() }
        let invalidLocales = ["e", "english", "en_US", "zh-汉", "en-", " en", "en-" + String(repeating: "12345678-", count: 8) + "US"]
        for locale in invalidLocales {
            var manifest = fixture.manifest; manifest.defaultLocale = locale
            #expect(throws: (any Error).self) { try PackageValidation.manifest(manifest) }
            manifest.defaultLocale = "en"; manifest.localizations = [locale: "locales/en.json"]
            #expect(throws: (any Error).self) { try PackageValidation.manifest(manifest) }
        }
        for path in ["../en.json", "locales/../en.json", "locales/sub/en.json", "/locales/en.json", "locales/en.js", "locales/en.json?query", "locales/é.json"] {
            var manifest = fixture.manifest; manifest.localizations = ["en": path]
            #expect(throws: (any Error).self) { try PackageValidation.manifest(manifest) }
        }
        for paths in [["en": "locales/en.json", "EN": "locales/other.json"],
                      ["en": "locales/en.json", "fr": "locales/EN.json"]] {
            var manifest = fixture.manifest; manifest.localizations = paths
            #expect(throws: (any Error).self) { try PackageValidation.manifest(manifest) }
        }
        var tooMany = fixture.manifest
        tooMany.localizations = Dictionary(uniqueKeysWithValues: (0..<17).map { index in
            ("en-A" + String(UnicodeScalar(65 + index)!), "locales/locale\(index).json")
        })
        #expect(throws: (any Error).self) { try PackageValidation.manifest(tooMany) }
    }

    @Test func missingMalformedOrNonStringCatalogsCannotBeInstalled() async throws {
        let fixture = try LocalizationPackageFixture(); defer { fixture.clean() }
        try fixture.write()
        let url = fixture.source.appendingPathComponent("locales/en.json")
        try FileManager.default.removeItem(at: url)
        await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source) }
        for payload in ["not json", #"{"plugin.name":42}"#, #"{"plugin.name":null}"#, #"{"plugin":{"name":"Nested"}}"#, #"["array"]"#, #"{"plugin.name":"\uD800"}"#, #"{"plugin.name":"\uDC00"}"#] {
            try Data(payload.utf8).write(to: url)
            await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source) }
        }
        try Data([0xff, 0xfe, 0x00]).write(to: url)
        await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source) }
        #expect(try await fixture.catalog.list().isEmpty)
    }

    @Test func unknownDisplayKeysCannotOverridePermissionsDefaultsOrMissingFields() async throws {
        let fixture = try LocalizationPackageFixture(); defer { fixture.clean() }
        for key in ["plugin.id", "plugin.allowedHosts", "fields.mode.defaultValue", "fields.mode.options.original.value",
                    "fields.missing.label", "fields.mode.options.missing.label", "plugin.nmae"] {
            try fixture.write(catalog: [key: "Override"])
            await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source) }
        }
        #expect(try await fixture.catalog.list().isEmpty)
    }

    @Test func labelsMustBeNonemptyAndUnicodeScalarDisplayLimitsAreEnforced() async throws {
        let fixture = try LocalizationPackageFixture(); defer { fixture.clean() }
        for key in ["plugin.name", "fields.mode.label", "fields.mode.options.original.label"] {
            for text in ["", " \n\t", String(repeating: "😀", count: 101)] {
                try fixture.write(catalog: [key: text])
                await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source) }
            }
        }
        for (key, count) in [("plugin.description", 4001), ("fields.mode.help", 4001), ("fields.mode.placeholder", 1001)] {
            try fixture.write(catalog: [key: String(repeating: "a", count: count)])
            await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source) }
        }
        try fixture.write(catalog: ["plugin.name": String(repeating: "😀", count: 100),
            "fields.mode.label": String(repeating: "e\u{301}", count: 50),
            "plugin.description": String(repeating: "a", count: 4000),
            "fields.mode.help": "", "fields.mode.placeholder": String(repeating: "a", count: 1000),
            "fields.mode.options.original.label": "Keep Original"])
        let installed = try await fixture.catalog.install(from: fixture.source)
        #expect(installed.localizedManifest(preferredLanguages: ["en"]).name.unicodeScalars.count == 100)
        #expect(installed.localizedManifest(preferredLanguages: ["en"]).fields[0].label.unicodeScalars.count == 100)
    }

    @Test func oversizedAndSymbolicLinkCatalogsAreRejectedWithoutReadingOutsidePackage() async throws {
        let fixture = try LocalizationPackageFixture(); defer { fixture.clean() }
        try fixture.write()
        let path = fixture.source.appendingPathComponent("locales/en.json")
        // Valid JSON plus harmless trailing whitespace proves the byte limit,
        // independently of field lengths or malformed JSON rejection.
        let valid = try JSONEncoder().encode(["plugin.name": "Valid"])
        var tooLarge = valid; tooLarge.append(Data(repeating: 0x20, count: 256 * 1024 + 1 - valid.count))
        try tooLarge.write(to: path)
        await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source) }
        let outside = fixture.root.appendingPathComponent("outside.json")
        try valid.write(to: outside)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: outside)
        await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source) }
        #expect(try Data(contentsOf: outside) == valid)
        #expect(try await fixture.catalog.list().isEmpty)
    }

    @Test(arguments: ["s3", "oss", "cos", "qiniu", "see", "imgur"])
    func allOfficialPackagesCarryCompleteOwnedCatalogs(name: String) async throws {
        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicOfficialLocalization-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try PluginCatalog(rootDirectory: root, bundledDirectories: [repository.appendingPathComponent("OfficialPlugins/\(name)")])
        let package = try #require(try await catalog.list().first)
        #expect(package.manifest.defaultLocale == "zh-Hans")
        #expect(Set(package.localizationCatalogs.keys) == Set(["en", "zh-Hans"]))
        for language in ["en", "zh-Hans"] {
            let messages = try #require(package.localizationCatalogs[language])
            #expect(messages["plugin.name"] != nil && messages["plugin.description"] != nil)
            for field in package.manifest.fields {
                let prefix = "fields.\(field.id)"
                #expect(messages["\(prefix).label"] != nil)
                if field.help != nil { #expect(messages["\(prefix).help"] != nil) }
                if field.placeholder != nil { #expect(messages["\(prefix).placeholder"] != nil) }
                for option in field.options ?? [] { #expect(messages["\(prefix).options.\(option.value).label"] != nil) }
            }
        }
        for language in ["en-GB", "zh-CN"] {
            let display = package.localizedManifest(preferredLanguages: [language])
            #expect(display.id == package.manifest.id)
            #expect(display.fields.map(\.id) == package.manifest.fields.map(\.id))
            #expect(display.fields.map(\.defaultValue) == package.manifest.fields.map(\.defaultValue))
            #expect(display.fields.map { $0.options?.map(\.value) } == package.manifest.fields.map { $0.options?.map(\.value) })
            #expect(display.allowedHosts == package.manifest.allowedHosts)
            #expect(display.endpointFields == package.manifest.endpointFields)
            #expect(display.requiredCapabilities == package.manifest.requiredCapabilities)
        }
        #expect(try await catalog.isTrusted(package), "Catalog loading must preserve explicitly bundled trust.")
    }
}
