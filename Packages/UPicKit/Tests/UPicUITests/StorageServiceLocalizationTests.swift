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
        #expect(StorageService.identify(plugin).brand == nil)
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
