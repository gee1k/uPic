import Foundation
import Testing
import UPicDomain
@testable import UPicUI

struct StorageServiceLocalizationTests {
    @Test func thirdPartyCatalogOwnsDisplayCopyWithoutHostTranslationOrChangingUserNames() {
        let plugin = package(id: "test.custom", name: "上传", displayName: "Provider 100% {filename}", description: "Plugin-owned description")
        let destination = Destination(name: "上传", pluginID: plugin.manifest.id)
        let displayed = StorageService.identify(destination, plugin: plugin)
        #expect(displayed.name == "Provider 100% {filename}")
        #expect(displayed.subtitle == "Plugin-owned description")
        #expect(StorageService.available(in: [plugin]).first?.name == displayed.name)
        #expect(storageServiceDisplayName(for: destination, plugin: plugin) == displayed.name)
        #expect(destination.name == "上传")
        #expect(plugin.manifest.name == "上传")
        #expect(StorageService.identify(destination, pluginName: "上传").name == "上传")
    }

    @Test func officialBrandPresetUsesInstalledPluginsOwnCatalog() {
        let plugin = package(id: "app.upic.oss", name: "阿里云 OSS", displayName: "Catalog-owned OSS", description: "Catalog-owned OSS description")
        let destination = Destination(name: "Personal Images", pluginID: plugin.manifest.id,
            configuration: [StorageService.presentationKey: "oss"])
        let preset = StorageService.available(in: [plugin]).first
        #expect(preset?.name == "Catalog-owned OSS")
        #expect(preset?.subtitle == "Catalog-owned OSS description")
        #expect(preset?.brand == "alibabacloud")
        #expect(StorageService.identify(destination, plugin: plugin).name == preset?.name)
        #expect(StorageService.identify(plugin).name == preset?.name)
    }

    @Test func s3ProviderAliasesRemainDistinctWhileGenericServiceUsesPluginCatalog() {
        let plugin = package(id: "app.upic.s3", name: "S3 兼容存储", displayName: "Catalog-owned S3", description: "Catalog-owned S3 description")
        let services = StorageService.available(in: [plugin])
        #expect(services.first { $0.id == "r2" }?.name == "Cloudflare R2")
        #expect(services.first { $0.id == "amazon" }?.name == "Amazon S3")
        #expect(services.first { $0.id == "minio" }?.name == "MinIO")
        #expect(services.first { $0.id == "s3" }?.name == "Catalog-owned S3")
        #expect(services.first { $0.id == "s3" }?.subtitle == "Catalog-owned S3 description")
        #expect(services.first { $0.id == "s3" }?.brand == "s3")
        let identifiedPlugin = StorageService.identify(plugin)
        #expect(identifiedPlugin.brand == "s3")
        #expect(identifiedPlugin.badgeVisual != nil)
        let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(StorageBrandAssets.png["s3"]?.prefix(8) == pngSignature)
    }

    @Test func newOfficialPluginBrandsHavePresetsArtworkAndVisualBadges() {
        let specs: [(pluginID: String, brand: String, expectedName: String)] = [
            ("app.upic.github", "github", "GitHub Catalog"),
            ("app.upic.lsky", "lsky", "Lsky Catalog"),
            ("app.upic.webdav", "webdav", "WebDAV Catalog"),
            ("app.upic.custom-http", "custom-http", "Custom HTTP Catalog")
        ]
        let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        for spec in specs {
            let plugin = package(id: spec.pluginID, name: spec.expectedName,
                                 displayName: spec.expectedName, description: "Desc \(spec.brand)")
            let destination = Destination(name: "My Target", pluginID: spec.pluginID)
            let identified = StorageService.identify(destination, plugin: plugin)
            #expect(identified.brand == spec.brand)
            #expect(identified.name == spec.expectedName)
            #expect(identified.subtitle == "Desc \(spec.brand)")
            #expect(identified.badgeVisual != nil)
            let png = StorageBrandAssets.png[spec.brand]
            #expect(png != nil)
            #expect(png?.prefix(8) == pngSignature)
            #expect(StorageService.available(in: [plugin]).first?.brand == spec.brand)
            #expect(StorageService.identify(plugin).brand == spec.brand)
        }
    }

    @Test func destinationSubtitleOmitsRedundantServiceNameWhenNamesMatch() {
        let r2 = StorageService.presets.first { $0.id == "r2" }!
        let defaultNamed = Destination(
            name: "Cloudflare R2",
            pluginID: "app.upic.s3",
            configuration: [
                StorageService.presentationKey: "r2",
                "publicBaseURL": "https://cdn.example.com"
            ]
        )
        #expect(r2.destinationSubtitle(for: defaultNamed, state: .ready) == "cdn.example.com")
        #expect(r2.destinationSubtitle(for: defaultNamed, state: .missing) == ConfigurationState.missing.label)

        let customNamed = Destination(
            name: "Work Assets",
            pluginID: "app.upic.s3",
            configuration: [
                StorageService.presentationKey: "r2",
                "publicBaseURL": "https://assets.example.com"
            ]
        )
        #expect(r2.destinationSubtitle(for: customNamed, state: .ready) == "Cloudflare R2 · assets.example.com")
        #expect(r2.destinationSubtitle(for: customNamed, state: .missing) == "Cloudflare R2 · \(ConfigurationState.missing.label)")

        let github = StorageService.presets.first { $0.id == "github" }!
        let defaultGitHub = Destination(
            name: "GitHub",
            pluginID: "app.upic.github",
            configuration: [
                "owner": "gee1k",
                "repo": "images"
            ]
        )
        #expect(github.destinationSubtitle(for: defaultGitHub, state: .ready) == "gee1k/images")

        let customGitHub = Destination(
            name: "Blog Repo",
            pluginID: "app.upic.github",
            configuration: [
                "owner": "gee1k",
                "repo": "images"
            ]
        )
        #expect(github.destinationSubtitle(for: customGitHub, state: .ready) == "GitHub · gee1k/images")

        let customDomainGitHub = Destination(
            name: "GitHub",
            pluginID: "app.upic.github",
            configuration: [
                "owner": "gee1k",
                "repo": "images",
                "customBaseURL": "https://img.example.com/blog"
            ]
        )
        #expect(github.destinationSubtitle(for: customDomainGitHub, state: .ready) == "img.example.com")

        let see = StorageService.presets.first { $0.id == "see" }!
        let defaultSee = Destination(
            name: "S.EE",
            pluginID: "app.upic.see",
            configuration: ["domain": "i.see.li"]
        )
        #expect(see.destinationSubtitle(for: defaultSee, state: .ready) == "i.see.li")
    }

    private func package(id: String, name: String, displayName: String, description: String) -> PluginPackage {
        let manifest = PluginManifest(id: id, name: name, sdkVersion: 2,
            description: "Inline fallback", requiredCapabilities: ["metadata.localization"],
            defaultLocale: "zh-Hans", localizations: ["en": "locales/en.json", "zh-Hans": "locales/zh-Hans.json"])
        let copy = ["plugin.name": displayName, "plugin.description": description]
        return PluginPackage(manifest: manifest, directory: URL(fileURLWithPath: "/unused-fixture"),
            localizationCatalogs: ["en": copy, "zh-Hans": copy])
    }
}
