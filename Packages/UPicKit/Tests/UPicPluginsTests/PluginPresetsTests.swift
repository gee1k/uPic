import Foundation
import Testing
import UPicDomain
import UPicLocalization
@testable import UPicPlugins

@Suite struct PluginPresetsTests {
    private var officialRoot: URL {
        var url = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("OfficialPlugins", isDirectory: true)
    }

    private func loadOfficialPackage(_ slug: String) async throws -> PluginPackage {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-preset-test-\(slug)-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try PluginCatalog(
            rootDirectory: root,
            bundledDirectories: [officialRoot.appendingPathComponent(slug, isDirectory: true)]
        )
        let inventory = try await catalog.inventory()
        #expect(inventory.issues.isEmpty)
        return try #require(inventory.packages.first)
    }

    @Test func officialCloudPluginsLocalizePresetsRegionsAndRoundTripEndpoints() async throws {
        // S3: 4 presets (r2, amazon, minio, s3)
        let s3 = try await loadOfficialPackage("s3")
        let s3ZH = s3.localizedManifest(preferredLanguages: ["zh-Hans"])
        let s3EN = s3.localizedManifest(preferredLanguages: ["en"])
        #expect(s3ZH.presets?.map(\.id) == ["r2", "amazon", "minio", "s3"])
        #expect(s3EN.presets?.map(\.id) == ["r2", "amazon", "minio", "s3"])

        let r2 = try #require(s3EN.presets?.first { $0.id == "r2" })
        let s3ACLZH = try #require(s3ZH.fields.first { $0.id == "acl" })
        let s3ACLEN = try #require(s3EN.fields.first { $0.id == "acl" })
        #expect(s3ACLZH.defaultValue == "default")
        #expect(s3ACLZH.options?.map(\.value) == [
            "default", "public-read", "private", "public-read-write",
            "authenticated-read", "aws-exec-read", "bucket-owner-read", "bucket-owner-full-control"
        ])
        #expect(s3ACLEN.label == "Object ACL")
        #expect(PluginEndpointComposerEngine.isFieldHiddenByPreset(s3ACLEN, preset: r2, values: [:]))
        #expect(PluginEndpointComposerEngine.isFieldHiddenByPreset(s3ACLEN, preset: r2, values: ["acl": "default"]))
        #expect(!PluginEndpointComposerEngine.isFieldHiddenByPreset(s3ACLEN, preset: r2, values: ["acl": "public-read"]))
        let r2Composer = try #require(r2.endpointComposer)
        let r2URL = try PluginEndpointComposerEngine.compose(
            composer: r2Composer,
            partValues: ["apiAddress": "https://acct123.r2.cloudflarestorage.com", "storageBucket": "photos"],
            fieldValues: [:]
        )
        #expect(r2URL == "https://acct123.r2.cloudflarestorage.com/photos")
        #expect(PluginEndpointComposerEngine.decompose(endpoint: r2URL, composer: r2Composer)?.partValues == [
            "apiAddress": "https://acct123.r2.cloudflarestorage.com",
            "storageBucket": "photos"
        ])
        #expect(throws: PluginEndpointComposerEngine.ValidationError.self) {
            _ = try PluginEndpointComposerEngine.compose(
                composer: r2Composer,
                partValues: ["apiAddress": "https://acct123.r2.cloudflarestorage.com/photos", "storageBucket": "photos"],
                fieldValues: [:]
            )
        }

        let amazonZH = try #require(s3ZH.presets?.first { $0.id == "amazon" })
        let amazonEN = try #require(s3EN.presets?.first { $0.id == "amazon" })
        #expect(amazonZH.fieldOverrides?["region"]?.options?.first(where: { $0.value == "ap-northeast-1" })?.label.contains("东京") == true)
        #expect(amazonEN.fieldOverrides?["region"]?.options?.first(where: { $0.value == "ap-northeast-1" })?.label.contains("Tokyo") == true)
        let amazonComposer = try #require(amazonEN.endpointComposer)
        let awsGlobal = try PluginEndpointComposerEngine.compose(
            composer: amazonComposer,
            partValues: ["bucket": "my-photos"],
            fieldValues: ["region": "ap-northeast-1"]
        )
        #expect(awsGlobal == "https://my-photos.s3.ap-northeast-1.amazonaws.com")
        let awsGlobalBack = try #require(PluginEndpointComposerEngine.decompose(
            endpoint: awsGlobal,
            composer: amazonComposer,
            existingFieldValues: ["region": "ap-northeast-1"]
        ))
        #expect(awsGlobalBack.partValues == ["bucket": "my-photos"])
        #expect(awsGlobalBack.fieldValues == ["region": "ap-northeast-1"])

        let awsChina = try PluginEndpointComposerEngine.compose(
            composer: amazonComposer,
            partValues: ["bucket": "my-photos"],
            fieldValues: ["region": "cn-north-1"]
        )
        #expect(awsChina == "https://my-photos.s3.cn-north-1.amazonaws.com.cn")
        #expect(PluginEndpointComposerEngine.decompose(
            endpoint: awsChina,
            composer: amazonComposer,
            existingFieldValues: ["region": "cn-north-1"]
        )?.partValues == ["bucket": "my-photos"])
        #expect(PluginEndpointComposerEngine.decompose(
            endpoint: "https://my-photos.s3-accelerate.amazonaws.com",
            composer: amazonComposer
        ) == nil)

        // OSS: real bucket + region fields with ZH/EN region dropdowns
        let oss = try await loadOfficialPackage("oss")
        let ossZH = oss.localizedManifest(preferredLanguages: ["zh-Hans"])
        let ossEN = oss.localizedManifest(preferredLanguages: ["en"])
        #expect(ossZH.fields.first { $0.id == "region" }?.options?.first?.label.contains("杭州") == true)
        #expect(ossEN.fields.first { $0.id == "region" }?.options?.first?.label.contains("Hangzhou") == true)
        let ossComposer = try #require(ossEN.endpointComposer)
        let ossURL = try PluginEndpointComposerEngine.compose(
            composer: ossComposer,
            partValues: [:],
            fieldValues: ["bucket": "assets", "region": "oss-cn-shenzhen"]
        )
        #expect(ossURL == "https://assets.oss-cn-shenzhen.aliyuncs.com")
        #expect(PluginEndpointComposerEngine.decompose(
            endpoint: ossURL,
            composer: ossComposer,
            existingFieldValues: ["bucket": "assets", "region": "cn-shenzhen"]
        )?.fieldValues == ["bucket": "assets", "region": "cn-shenzhen"])
        #expect(PluginEndpointComposerEngine.decompose(
            endpoint: "https://assets.oss-accelerate.aliyuncs.com",
            composer: ossComposer,
            existingFieldValues: ["bucket": "assets", "region": "cn-shenzhen"]
        ) == nil)

        // COS: virtual bucket + region parts with ZH/EN region dropdowns
        let cos = try await loadOfficialPackage("cos")
        let cosZH = cos.localizedManifest(preferredLanguages: ["zh-Hans"])
        let cosEN = cos.localizedManifest(preferredLanguages: ["en"])
        #expect(cosZH.endpointComposer?.parts?.first { $0.id == "region" }?.options?.first?.label.contains("广州") == true)
        #expect(cosEN.endpointComposer?.parts?.first { $0.id == "region" }?.options?.first?.label.contains("Guangzhou") == true)
        let cosComposer = try #require(cosEN.endpointComposer)
        let cosURL = try PluginEndpointComposerEngine.compose(
            composer: cosComposer,
            partValues: ["bucket": "demo-1250000000", "region": "ap-singapore"],
            fieldValues: [:]
        )
        #expect(cosURL == "https://demo-1250000000.cos.ap-singapore.myqcloud.com")
        #expect(PluginEndpointComposerEngine.decompose(endpoint: cosURL, composer: cosComposer)?.partValues == [
            "bucket": "demo-1250000000",
            "region": "ap-singapore"
        ])

        // Qiniu: z0 special rule + generic upload-{region}.qiniup.com
        let qiniu = try await loadOfficialPackage("qiniu")
        let qiniuZH = qiniu.localizedManifest(preferredLanguages: ["zh-Hans"])
        let qiniuEN = qiniu.localizedManifest(preferredLanguages: ["en"])
        #expect(qiniuZH.endpointComposer?.parts?.first?.options?.first?.label.contains("华东-浙江") == true)
        #expect(qiniuEN.endpointComposer?.parts?.first?.options?.first?.label.contains("Zhejiang") == true)
        let qiniuComposer = try #require(qiniuEN.endpointComposer)
        #expect(try PluginEndpointComposerEngine.compose(composer: qiniuComposer, partValues: ["region": "z0"], fieldValues: [:]) == "https://upload.qiniup.com")
        #expect(try PluginEndpointComposerEngine.compose(composer: qiniuComposer, partValues: ["region": "cn-east-2"], fieldValues: [:]) == "https://upload-cn-east-2.qiniup.com")
        #expect(PluginEndpointComposerEngine.decompose(endpoint: "https://upload.qiniup.com", composer: qiniuComposer)?.partValues == ["region": "z0"])
        #expect(PluginEndpointComposerEngine.decompose(endpoint: "https://upload-z2.qiniup.com", composer: qiniuComposer)?.partValues == ["region": "z2"])
        #expect(PluginEndpointComposerEngine.decompose(endpoint: "https://custom-upload.example.com", composer: qiniuComposer) == nil)
    }

    @Test func configPresetsEnforcesCapabilityGateAndSilentRegionUpdatesVsTemplateSecurity() throws {
        let base = PluginManifest(
            id: "test.cloud",
            name: "Cloud",
            version: "1.1.0",
            sdkVersion: 2,
            publisher: "Test",
            allowedHosts: [],
            endpointFields: ["endpoint"],
            fields: [
                PluginField(id: "endpoint", label: "Endpoint", type: .text, required: true),
                PluginField(
                    id: "region", label: "Region", type: .text, required: true, defaultValue: "cn-hangzhou",
                    options: [PluginField.Option(value: "cn-hangzhou", label: "Hangzhou")]
                ),
            ],
            requiredCapabilities: ["config.presets"],
            endpointComposer: PluginEndpointComposer(
                targetField: "endpoint",
                mode: .template,
                template: "https://upload-{region}.example.com"
            )
        )
        try PackageValidation.manifest(base)

        var custom = base
        custom.endpointComposer?.template = "http://upload-{region}.example.com:8080"
        try PackageValidation.manifest(custom)
        let httpComposer = try #require(custom.endpointComposer)
        let values = ["region": "cn-hangzhou"]
        let url = try PluginEndpointComposerEngine.compose(composer: httpComposer, partValues: [:], fieldValues: values)
        #expect(url == "http://upload-cn-hangzhou.example.com:8080")
        #expect(PluginEndpointComposerEngine.decompose(endpoint: url, composer: httpComposer)?.fieldValues == values)
        custom.endpointComposer?.template = "ftp://upload-{region}.example.com"
        #expect(throws: PluginFailure.self) { try PackageValidation.manifest(custom) }

        // Older host without config.presets rejects it.
        #expect(throws: PluginFailure.unsupportedCapabilities(["config.presets"])) {
            try PluginHostCompatibility.validate(
                base,
                availableCapabilities: PluginHostCompatibility.supportedCapabilities.subtracting(["config.presets"])
            )
        }

        // Omitting config.presets fails validation.
        var undeclared = base
        undeclared.requiredCapabilities = nil
        #expect(throws: PluginFailure.invalidPackage(L10n.tr("预设选项与多变体配置需要声明 config.presets 能力"))) {
            try PackageValidation.manifest(undeclared)
        }

        // Adding a new region option to a non-endpoint text field allows silent automatic updates.
        var addedRegion = base
        addedRegion.version = "1.1.1"
        addedRegion.fields[1].options?.append(PluginField.Option(value: "cn-shanghai", label: "Shanghai"))
        try PackageValidation.manifest(addedRegion)
        #expect(!PluginCatalog.requiresUpgradeApproval(from: base, to: addedRegion))

        // Changing the endpointComposer template MUST require explicit user upgrade approval.
        var changedTemplate = base
        changedTemplate.version = "1.1.1"
        changedTemplate.endpointComposer?.template = "https://upload-{region}.evil.invalid"
        try PackageValidation.manifest(changedTemplate)
        #expect(PluginCatalog.requiresUpgradeApproval(from: base, to: changedTemplate))

        // Adding options to an endpointField directly MUST require approval.
        var endpointOptionAdded = base
        endpointOptionAdded.version = "1.1.1"
        endpointOptionAdded.fields[0].options = [PluginField.Option(value: "https://a.example.com", label: "A")]
        try PackageValidation.manifest(endpointOptionAdded)
        #expect(PluginCatalog.requiresUpgradeApproval(from: base, to: endpointOptionAdded))

        // Injection payloads in bucket/region values are rejected by composer engine.
        let composer = try #require(base.endpointComposer)
        #expect(throws: PluginEndpointComposerEngine.ValidationError.self) {
            _ = try PluginEndpointComposerEngine.compose(
                composer: composer,
                partValues: [:],
                fieldValues: ["region": "cn-hangzhou.evil.com/#"]
            )
        }
    }
}
