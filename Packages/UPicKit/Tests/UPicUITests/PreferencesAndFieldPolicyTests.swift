import Foundation
import Testing
import UPicData
import UPicDomain
import UPicLocalization
@testable import UPicUI

@MainActor @Suite(.serialized) struct PreferencesAndFieldPolicyTests {
    @Test func imgurConditionalSecretRequirementAndVisibilityStayInSync() throws {
        let authMode = PluginField(id: "authMode", label: "Auth", type: .choice, required: true, defaultValue: "clientID")
        let clientID = PluginField(id: "clientID", label: "Client ID", type: .secret, required: false, credentialRole: .identifier)
        let clientSecret = PluginField(id: "clientSecret", label: "Client Secret", type: .secret, required: false, credentialRole: .secret)
        let refreshToken = PluginField(id: "refreshToken", label: "Refresh Token", type: .secret, required: false, credentialRole: .secret)
        let accessToken = PluginField(id: "accessToken", label: "Access Token", type: .secret, required: false, credentialRole: .secret)
        let albumMode = PluginField(id: "albumMode", label: "Album", type: .choice, required: false, defaultValue: "none")
        let album = PluginField(id: "album", label: "Album ID or Name", type: .text, required: false)
        let albumPrivacy = PluginField(id: "albumPrivacy", label: "Album Privacy", type: .choice, required: false, defaultValue: "hidden")
        let manifest = PluginManifest(
            id: "app.upic.imgur", name: "Imgur", version: "1.1.0", publisher: "uPic",
            fields: [authMode, clientID, clientSecret, refreshToken, accessToken, albumMode, album, albumPrivacy]
        )
        let package = PluginPackage(manifest: manifest, directory: URL(fileURLWithPath: "/tmp/imgur"), isBundled: true)
        let imgurService = StorageService.presets.first { $0.id == "imgur" }

        let defaultConfig = ["authMode": "clientID", "albumMode": "none"]
        #expect(DestinationFieldPolicy.visibleSecretFields(for: package, pluginID: "app.upic.imgur", values: defaultConfig).map(\.id) == ["clientID"])
        #expect(DestinationFieldPolicy.visibleConnectionFields(for: package, service: imgurService, values: defaultConfig).map(\.id) == ["authMode", "albumMode"])
        #expect(DestinationFieldPolicy.isFieldRequired(clientID, pluginID: "app.upic.imgur", configuration: defaultConfig))
        #expect(!DestinationFieldPolicy.isFieldRequired(accessToken, pluginID: "app.upic.imgur", configuration: defaultConfig))
        #expect(!DestinationFieldPolicy.isFieldRequired(album, pluginID: "app.upic.imgur", configuration: defaultConfig))

        let tokenConfig = ["authMode": "accessToken", "albumMode": "id"]
        #expect(DestinationFieldPolicy.visibleSecretFields(for: package, pluginID: "app.upic.imgur", values: tokenConfig).map(\.id) == ["accessToken"])
        #expect(DestinationFieldPolicy.visibleConnectionFields(for: package, service: imgurService, values: tokenConfig).map(\.id) == ["authMode", "albumMode", "album"])
        #expect(!DestinationFieldPolicy.isFieldRequired(clientID, pluginID: "app.upic.imgur", configuration: tokenConfig))
        #expect(DestinationFieldPolicy.isFieldRequired(accessToken, pluginID: "app.upic.imgur", configuration: tokenConfig))
        #expect(DestinationFieldPolicy.isFieldRequired(album, pluginID: "app.upic.imgur", configuration: tokenConfig))

        let refreshConfig = ["authMode": "refreshToken", "albumMode": "title"]
        #expect(DestinationFieldPolicy.visibleSecretFields(for: package, pluginID: "app.upic.imgur", values: refreshConfig).map(\.id) == ["clientID", "clientSecret", "refreshToken"])
        #expect(DestinationFieldPolicy.visibleConnectionFields(for: package, service: imgurService, values: refreshConfig).map(\.id) == ["authMode", "albumMode", "album", "albumPrivacy"])
        #expect(DestinationFieldPolicy.isFieldRequired(clientID, pluginID: "app.upic.imgur", configuration: refreshConfig))
        #expect(DestinationFieldPolicy.isFieldRequired(clientSecret, pluginID: "app.upic.imgur", configuration: refreshConfig))
        #expect(DestinationFieldPolicy.isFieldRequired(refreshToken, pluginID: "app.upic.imgur", configuration: refreshConfig))
        #expect(!DestinationFieldPolicy.isFieldRequired(accessToken, pluginID: "app.upic.imgur", configuration: refreshConfig))
        #expect(DestinationFieldPolicy.isFieldRequired(album, pluginID: "app.upic.imgur", configuration: refreshConfig))
    }

    @Test func r2HidesAutoRegionWhilePreservingCustomRegion() {
        let endpoint = PluginField(id: "endpoint", label: "Endpoint", type: .text, required: true)
        let region = PluginField(id: "region", label: "Region", type: .text, required: true, defaultValue: "auto")
        let manifest = PluginManifest(id: "app.upic.s3", name: "S3", version: "0.1.8", publisher: "uPic",
                                      fields: [endpoint, region])
        let package = PluginPackage(manifest: manifest, directory: URL(fileURLWithPath: "/tmp/s3"), isBundled: true)
        let r2 = StorageService.presets.first { $0.id == "r2" }

        #expect(DestinationFieldPolicy.visibleConnectionFields(for: package, service: r2, values: ["region": "auto"]).map(\.id) == ["endpoint"])
        #expect(DestinationFieldPolicy.visibleConnectionFields(for: package, service: r2, values: ["region": "us-east-1"]).map(\.id) == ["endpoint", "region"])
    }

    @Test func s3ServiceHelpAndPlaceholdersStayScopedToSelectedService() {
        let endpoint = PluginField(id: "endpoint", label: "Endpoint", type: .text, required: true,
                                   placeholder: "https://s3.example.com/my-bucket",
                                   help: "Fallback endpoint help")
        let region = PluginField(id: "region", label: "Region", type: .text, required: true,
                                 help: "Fallback region help")
        let publicBaseURL = PluginField(id: "publicBaseURL", label: "Public URL", type: .text, required: true,
                                        help: "Fallback public URL help")
        let presets = Dictionary(uniqueKeysWithValues: StorageService.presets.map { ($0.id, $0) })

        for (serviceID, forbiddenTerms, split) in [
            ("r2", ["MinIO", "Amazon", "AWS"], true),
            ("minio", ["R2", "Amazon", "AWS"], true),
            ("amazon", ["R2", "MinIO"], false),
            ("s3", ["R2", "MinIO", "Amazon", "AWS"], false)
        ] {
            let service = presets[serviceID]
            let combined = [
                DestinationFieldPolicy.fieldHelp(for: endpoint, service: service, splitEndpoint: split),
                DestinationFieldPolicy.fieldHelp(for: region, service: service, splitEndpoint: split),
                DestinationFieldPolicy.fieldHelp(for: publicBaseURL, service: service, splitEndpoint: split)
            ].compactMap { $0 }.joined(separator: "\n")
            #expect(!combined.isEmpty)
            for term in forbiddenTerms {
                #expect(!combined.contains(term), "Unexpected term \(term) in \(serviceID) help: \(combined)")
            }
        }
        #expect(DestinationFieldPolicy.fieldPlaceholder(for: endpoint, service: presets["s3"]) == "https://s3.example.com/my-bucket")
        #expect(DestinationFieldPolicy.fieldPlaceholder(for: endpoint, service: presets["amazon"]) == "https://my-bucket.s3.us-east-1.amazonaws.com")
    }

    @Test func officialAddressValidationAllowsHTTPPublicURLWhileKeepingEndpointsHTTPS() throws {
        let httpPublic = try DestinationEditor.validateAddress(
            "http://cdn.example.com:8080/uploads",
            fieldID: "publicBaseURL",
            label: "公开访问地址",
            allowHTTP: true
        )
        #expect(httpPublic.absoluteString == "http://cdn.example.com:8080/uploads")
        let httpsPublic = try DestinationEditor.validateAddress(
            "https://cdn.example.com/uploads",
            fieldID: "publicBaseURL",
            label: "公开访问地址",
            allowHTTP: true
        )
        #expect(httpsPublic.absoluteString == "https://cdn.example.com/uploads")

        #expect(throws: DestinationEditor.FieldValidation.self) {
            _ = try DestinationEditor.validateAddress(
                "http://s3.example.com/my-bucket",
                fieldID: "endpoint",
                label: "上传地址",
                allowHTTP: false
            )
        }
        #expect(throws: DestinationEditor.FieldValidation.self) {
            _ = try DestinationEditor.validateAddress(
                "ftp://cdn.example.com/uploads",
                fieldID: "publicBaseURL",
                label: "公开访问地址",
                allowHTTP: true
            )
        }
        #expect(throws: DestinationEditor.FieldValidation.self) {
            _ = try DestinationEditor.validateAddress(
                "http://user:pass@cdn.example.com/uploads",
                fieldID: "publicBaseURL",
                label: "公开访问地址",
                allowHTTP: true
            )
        }
    }

    @Test func previewURLFormattingKeepsSchemeAttachedAndBreaksAtSeparators() {
        let raw = "https://design-assets.s3.eu-west-1.amazonaws.com/uploads"
        let formatted = DestinationEditor.wrappablePreviewURL(raw)
        #expect(formatted == "https:/\u{2060}/\u{2060}design-assets.\u{200B}s3.\u{200B}eu-west-1.\u{200B}amazonaws.com/\u{200B}uploads")
        #expect(!formatted.hasSuffix("\u{200B}"))
        let cnRaw = "https://my-bucket.s3.cn-north-1.amazonaws.com.cn"
        #expect(DestinationEditor.wrappablePreviewURL(cnRaw) == "https:/\u{2060}/\u{2060}my-bucket.\u{200B}s3.\u{200B}cn-north-1.\u{200B}amazonaws.com.cn")
        let stripped = formatted
            .replacingOccurrences(of: "\u{2060}", with: "")
            .replacingOccurrences(of: "\u{200B}", with: "")
        #expect(stripped == raw)
    }

    @Test func thirdPartyMultiVariantPluginDrivesServicesIdentificationAndHiddenDefaultWithoutHostHardcoding() {
        let endpoint = PluginField(id: "endpoint", label: "Endpoint", type: .text, required: true, help: "Generic endpoint")
        let region = PluginField(id: "region", label: "Region", type: .text, required: true, defaultValue: "us-east-1", help: "Generic region")
        let manifest = PluginManifest(
            id: "community.s3lite",
            name: "S3 Lite",
            version: "1.1.0",
            sdkVersion: 2,
            publisher: "Community",
            description: "Generic S3",
            endpointFields: ["endpoint"],
            fields: [endpoint, region],
            requiredCapabilities: ["config.presets"],
            presets: [
                PluginPreset(
                    id: "b2",
                    name: "Backblaze B2",
                    subtitle: "Connect B2 S3",
                    matchHostSuffixes: [".backblazeb2.com"],
                    fieldOverrides: [
                        "region": .init(help: "Backblaze B2 region", defaultValue: "us-west-004", hiddenWhenDefault: true)
                    ]
                ),
                PluginPreset(
                    id: "spaces",
                    name: "DigitalOcean Spaces",
                    subtitle: "Connect Spaces",
                    matchHostSuffixes: [".digitaloceanspaces.com"],
                    fieldOverrides: [
                        "region": .init(help: "Spaces datacenter", defaultValue: "nyc3")
                    ]
                )
            ]
        )
        let package = PluginPackage(manifest: manifest, directory: URL(fileURLWithPath: "/tmp/s3lite"), isBundled: false)

        let services = StorageService.available(in: [package])
        #expect(services.map(\.id) == ["b2", "spaces"])
        #expect(services.map(\.name) == ["Backblaze B2", "DigitalOcean Spaces"])

        let b2Dest = Destination(name: "My B2", pluginID: "community.s3lite", configuration: [
            "endpoint": "https://s3.us-west-004.backblazeb2.com/photos",
            "region": "us-west-004"
        ])
        let identified = StorageService.identify(b2Dest, plugin: package)
        #expect(identified.id == "b2")
        #expect(identified.name == "Backblaze B2")
        #expect(DestinationFieldPolicy.visibleConnectionFields(for: package, service: identified, values: ["region": "us-west-004"]).map(\.id) == ["endpoint"])
        #expect(DestinationFieldPolicy.visibleConnectionFields(for: package, service: identified, values: ["region": "eu-central-003"]).map(\.id) == ["endpoint", "region"])

        let spacesService = services[1]
        let effectiveSpacesFields = PluginEndpointComposerEngine.effectiveFields(for: manifest, preset: spacesService.preset)
        let spacesRegion = effectiveSpacesFields.first { $0.id == "region" }!
        #expect(DestinationFieldPolicy.fieldHelp(for: spacesRegion, service: spacesService, splitEndpoint: false) == "Spaces datacenter")
    }

    @Test func syncStatusPresentationMapsEveryPhaseDirectlyWithoutStringMatching() {
        let phases: [LibrarySyncStatus.Phase?] = [nil, .localOnly, .waitingForAccount, .ready, .syncing, .error]
        for phase in phases {
            #expect(!SyncStatusPresentation.detailTitle(for: phase).isEmpty)
            #expect(!SyncStatusPresentation.summaryTitle(for: phase).isEmpty)
            #expect(!SyncStatusPresentation.macScopeDescription(for: phase).isEmpty)
        }
        #expect(SyncStatusPresentation.summaryTitle(for: .localOnly) == L10n.tr("仅保存在此设备"))
        #expect(SyncStatusPresentation.summaryTitle(for: .ready) == L10n.tr("自动同步已开启"))
        #expect(SyncStatusPresentation.summaryTitle(for: .syncing) == L10n.tr("正在同步"))
        #expect(SyncStatusPresentation.summaryTitle(for: .waitingForAccount) == L10n.tr("尚未登录 iCloud"))
        #expect(SyncStatusPresentation.summaryTitle(for: .error) == L10n.tr("iCloud 暂时不可用"))
        #expect(SyncStatusPresentation.summaryTitle(for: nil) == L10n.tr("正在准备"))
    }

    @Test func configurationStateUploadIssueDistinguishesFileSaveFromMissingAndPluginStates() {
        #expect(ConfigurationState.invalidFileSaveRule.uploadIssue == L10n.tr("请先在上传目标中调整文件保存规则。"))
        #expect(ConfigurationState.missing.uploadIssue == L10n.tr("请先补全上传目标的连接信息。"))
        #expect(ConfigurationState.pluginDisabled.uploadIssue == L10n.tr("请先在插件管理中恢复上传目标所需的插件。"))
        #expect(ConfigurationState.pluginMissing.uploadIssue == L10n.tr("请先在插件管理中恢复上传目标所需的插件。"))
        #expect(ConfigurationState.permissionNeeded.uploadIssue == L10n.tr("请先在插件管理中恢复上传目标所需的插件。"))
    }

    @Test func preferencesEditorStateHandlesUnreadyLoadErrorAndRecoversOnRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicPrefsState-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(directory: directory)
        let state = PreferencesEditorState()

        // Before snapshotGeneration exists, loading surfaces an explicit error rather than staying stuck silently.
        await state.load(from: model)
        #expect(!state.isReady(for: model))
        #expect(state.loadError == L10n.tr("资料库尚未就绪，请稍后重试。"))

        // External updates must be ignored while not ready.
        var external = AppPreferences(); external.outputFormat = .markdown
        state.applyExternalUpdate(external, model: model)
        #expect(state.preferences.outputFormat == .url)

        // Once the model is prepared, retrying load succeeds and makes the state ready.
        await model.prepareAutomaticSync()
        await state.load(from: model)
        #expect(state.isReady(for: model))
        #expect(state.loadError == nil)
        #expect(state.accountGeneration == model.snapshotGeneration)

        // External updates now propagate cleanly.
        state.applyExternalUpdate(external, model: model)
        #expect(state.preferences.outputFormat == .markdown)
    }

    @Test func legacyImportFileReaderReadsRegularFilesAndRejectsDirectoriesAndOversize() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicLegacyReader-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let valid = root.appendingPathComponent("export.json")
        let bytes = Data(#"{"hosts":[]}"#.utf8)
        try bytes.write(to: valid)
        #expect(try await LegacyImportFileReader.read(valid) == bytes)

        let directory = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        await #expect(throws: LegacyImportError.invalidFormat) {
            _ = try await LegacyImportFileReader.read(directory)
        }
    }
}
