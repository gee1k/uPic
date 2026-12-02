import Foundation
import Testing
import UPicDomain

struct DomainPluginLocalizationTests {
    @Test func legacyManifestDecodesAndRemainsUnchangedWithoutCatalogs() throws {
        let bytes = Data(#"{"id":"test.legacy-locale","name":"Legacy inline name","version":"1.0.0","sdkVersion":1,"publisher":"Fixture","description":"Inline description","entry":"plugin.js","allowedHosts":[],"endpointFields":[],"fields":[]}"#.utf8)
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: bytes)
        #expect(manifest.defaultLocale == nil)
        #expect(manifest.localizations == nil)
        let package = PluginPackage(manifest: manifest, directory: FileManager.default.temporaryDirectory)
        #expect(package.localizedManifest(preferredLanguages: ["en-GB", "zh-CN"]) == manifest)
        #expect(try JSONDecoder().decode(PluginManifest.self, from: JSONEncoder().encode(manifest)) == manifest)
    }

    @Test func regionalEnglishUsesEnglishAndFallsBackPerMissingKey() {
        let package = fixture(catalogs: [
            "en": ["plugin.name": "English Name", "fields.mode.options.original.label": "Keep Original"],
            "zh-Hans": ["plugin.name": "默认名称", "plugin.description": "默认说明", "fields.mode.label": "默认标签"]
        ])
        let localized = package.localizedManifest(preferredLanguages: ["en-GB"])
        #expect(localized.name == "English Name")
        #expect(localized.description == "默认说明")
        #expect(localized.fields[0].label == "默认标签")
        #expect(localized.fields[0].help == "Inline help")
        #expect(localized.fields[0].placeholder == "Inline placeholder")
        #expect(localized.fields[0].options?.first?.label == "Keep Original")
    }

    @Test func preferenceListPrecedesDeclaredDefaultForEachKey() {
        let package = fixture(catalogs: [
            "en": ["plugin.name": "English Name"],
            "fr": ["plugin.description": "Description française", "fields.mode.help": "Aide française"],
            "zh-Hans": ["plugin.description": "默认说明", "fields.mode.label": "默认标签"]
        ])
        let localized = package.localizedManifest(preferredLanguages: ["en-AU", "fr-CA"])
        #expect(localized.name == "English Name")
        #expect(localized.description == "Description française")
        #expect(localized.fields[0].help == "Aide française")
        #expect(localized.fields[0].label == "默认标签")
    }

    @Test(arguments: [("zh-CN", "简体"), ("zh-SG", "简体"), ("zh-TW", "繁體"), ("zh-HK", "繁體"),
                      ("zh-Hant-CN", "繁體"), ("zh-Hans-HK", "简体")])
    func chineseRegionalTagsRespectTheRequestedScript(argument: (String, String)) {
        let package = fixture(catalogs: ["zh-Hans": ["plugin.name": "简体"], "zh-Hant": ["plugin.name": "繁體"]])
        #expect(package.localizedManifest(preferredLanguages: [argument.0]).name == argument.1)
    }

    @Test func traditionalRequestDoesNotPickSimplifiedUnlessDeclaredAsFallback() {
        var manifest = fixture(catalogs: [:]).manifest
        manifest.defaultLocale = "en"
        let package = PluginPackage(manifest: manifest, directory: FileManager.default.temporaryDirectory,
            localizationCatalogs: ["zh-Hans": ["plugin.name": "简体"], "en": ["plugin.name": "English Fallback"]])
        #expect(package.localizedManifest(preferredLanguages: ["zh-TW"]).name == "English Fallback")
    }

    @Test func catalogValuesAreLiteralAndNeverChangeExecutionMetadata() {
        let literal = "100% %@ {filename} {url}"
        let package = fixture(catalogs: ["en": ["plugin.name": literal, "fields.mode.label": literal,
            "fields.mode.help": "", "fields.mode.placeholder": "", "fields.mode.options.original.label": literal]])
        let original = package.manifest
        let localized = package.localizedManifest(preferredLanguages: ["EN_us"])
        #expect(localized.name == literal)
        #expect(localized.fields[0].label == literal)
        #expect(localized.fields[0].help == "")
        #expect(localized.fields[0].placeholder == "")
        #expect(localized.fields[0].options?.first?.label == literal)
        #expect(localized.fields[0].defaultValue == original.fields[0].defaultValue)
        #expect(localized.fields[0].options?.first?.value == "original")
        #expect(localized.fields[0].type == original.fields[0].type)
        #expect(localized.fields[0].required == original.fields[0].required)
        #expect(localized.fields[0].credentialRole == original.fields[0].credentialRole)
        #expect(localized.id == original.id && localized.version == original.version)
        #expect(localized.entry == original.entry && localized.requiredCapabilities == original.requiredCapabilities)
        #expect(localized.allowedHosts == original.allowedHosts && localized.endpointFields == original.endpointFields)
        #expect(localized.publisher == original.publisher && localized.updateURL == original.updateURL)
        #expect(localized.defaultLocale == original.defaultLocale && localized.localizations == original.localizations)
        #expect(package.manifest == original, "A display copy must never replace the execution manifest.")
    }

    @Test func unsupportedLanguagesAndEmptyPreferenceListUseDefaultThenInline() {
        let package = fixture(catalogs: ["zh-Hans": ["plugin.name": "默认名称"]])
        for languages in [["de-DE"], []] as [[String]] {
            let localized = package.localizedManifest(preferredLanguages: languages)
            #expect(localized.name == "默认名称")
            #expect(localized.description == "Inline description")
            #expect(localized.fields[0].options?.first?.label == "Inline option")
        }
    }

    private func fixture(catalogs: [String: [String: String]]) -> PluginPackage {
        let manifest = PluginManifest(id: "test.plugin-locale", name: "Inline name", sdkVersion: 2,
            publisher: "Fixture Publisher", description: "Inline description", updateURL: "https://updates.example.invalid/index.json",
            allowedHosts: ["upload.example.invalid"], endpointFields: ["endpoint"], fields: [
                PluginField(id: "mode", label: "Inline label", type: .choice, required: true,
                    placeholder: "Inline placeholder", defaultValue: "original", help: "Inline help",
                    options: [.init(value: "original", label: "Inline option")]),
                PluginField(id: "endpoint", label: "Endpoint")
            ], requiredCapabilities: ["metadata.localization"], defaultLocale: "zh-Hans",
            localizations: ["en": "locales/en.json", "zh-Hans": "locales/zh-Hans.json"])
        return PluginPackage(manifest: manifest, directory: FileManager.default.temporaryDirectory,
            localizationCatalogs: catalogs)
    }
}
