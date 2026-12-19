import Foundation
import Testing
import UPicDomain
import UPicLocalization
@testable import UPicUI

@MainActor struct DestinationEditorTests {
    @Test func endpointValidationMatchesUploadModes() throws {
        let query = "http://[::1]:9000/bucket?signature=a%2Bb"
        #expect(try DestinationEditor.validateAddress(query, fieldID: "endpoint", label: "URL", allowQuery: true).absoluteString == query)
        for url in ["ftp://host/upload", "http://me:password@host/upload", "https://host/upload#part",
                    "http://host:0/", "http://host:/upload", "https://host:65536/", "http://[::1]:99999/"] {
            #expect(throws: DestinationEditor.FieldValidation.self) {
                _ = try DestinationEditor.validateAddress(url, fieldID: "endpoint", label: "URL", allowQuery: true)
            }
        }
        #expect(throws: DestinationEditor.FieldValidation.self) {
            _ = try DestinationEditor.validateAddress(query, fieldID: "endpoint", label: "URL")
        }
        #expect(throws: DestinationEditor.FieldValidation.self) {
            _ = try DestinationEditor.validateAddress("https://oss.example.com/path", fieldID: "endpoint", label: "URL", ossEndpoint: true)
        }
        _ = try DestinationEditor.validateAddress("https://oss.example.com/", fieldID: "endpoint", label: "URL", ossEndpoint: true)
        for bucket in ["ab", ".test", "a.b", "a-b-", "ABC", String(repeating: "a", count: 64)] {
            #expect(throws: DestinationEditor.FieldValidation.self) {
                try DestinationEditor.validateServiceOptions(pluginID: "app.upic.oss", values: ["bucket": bucket])
            }
        }
        try DestinationEditor.validateServiceOptions(pluginID: "app.upic.oss", values: ["bucket": "a-b"])
    }

    @Test func composerUsesLocalizedLabelsForRealFields() throws {
        let composer = PluginEndpointComposer(targetField: "endpoint", mode: .template, template: "https://{bucket}.{region}.example")
        let labels = ["bucket": "Storage Bucket", "region": "Storage Region"]
        for (id, label) in labels {
            var values = ["bucket": "test", "region": "test"]
            values[id] = ""
            do {
                _ = try PluginEndpointComposerEngine.compose(composer: composer, partValues: [:], fieldValues: values, fieldLabels: labels)
                Issue.record("Missing field accepted")
            } catch let issue as PluginEndpointComposerEngine.ValidationError {
                #expect(issue.fieldID == id)
                #expect(issue.message == L10n.tr("请填写\(label)。"))
            }
        }
    }

    @Test func providerSpecificFieldRules() throws {
        let http = try #require(StorageService.presets.first { $0.id == "custom-http" })
        let fields = ["endpoint", "fileField", "extraFieldsJSON"].map { PluginField(id: $0, label: $0) }
        #expect(DestinationFieldPolicy.visibleConnectionFields(for: fields, service: http, values: ["bodyMode": "binary"]) == [fields[0]])
        #expect(DestinationFieldPolicy.visibleConnectionFields(for: fields, service: http, values: ["bodyMode": "multipart"]) == fields)
        let anonymous = ["authMode": "clientID", "albumMode": "title"]
        #expect(throws: DestinationEditor.FieldValidation.self) {
            try DestinationEditor.validateServiceOptions(pluginID: "app.upic.imgur", values: anonymous)
        }
        try DestinationEditor.validateServiceOptions(pluginID: "app.upic.imgur", values: ["authMode": "clientID", "albumMode": "id"])
        try DestinationEditor.validateServiceOptions(pluginID: "app.upic.imgur", values: ["authMode": "accessToken", "albumMode": "title"])
    }

    @Test func credentialsAndTemplateTokensPreserveSignificantInput() {
        let token = PluginField(id: "token", label: "Token", type: .secret)
        #expect(DestinationEditor.normalizedValue(" abc \n", for: token) == "abc")
        let pem = "-----BEGIN KEY-----\r\nabc\r\n-----END KEY-----\r\n"
        #expect(DestinationEditor.normalizedValue(pem, for: token) == pem)
        let multiline = PluginField(id: "key", label: "Key", type: .secret, multiline: true)
        #expect(DestinationEditor.normalizedValue(" key\n", for: multiline) == " key\n")
        let year = FileSaveOptionsEditor.appendingToken("year", to: "", kind: .directory)
        #expect(year == "{year}")
        #expect(FileSaveOptionsEditor.appendingToken("month", to: year, kind: .directory) == "{year}/{month}")
        #expect(FileSaveOptionsEditor.appendingToken("month", to: year + "/", kind: .directory) == "{year}/{month}")
        #expect(FileSaveOptionsEditor.appendingToken("month", to: year, kind: .name) == "{year}{month}")
    }

    @Test func duplicatesRetainSettingsAndUseIndependentIdentity() {
        let original = Destination(name: "Photos", pluginID: "app.upic.s3", configuration: ["secretKey": "test"],
                                   imageOptions: .init(maximumDimension: 800), configuredPluginVersion: "1.2.1",
                                   fileSaveOptions: .init(directoryMode: .root), urlSuffix: "?style=thumb")
        let copy = original.duplicate(existingNames: [original.name])
        #expect(copy.id != original.id && copy.revision != original.revision)
        #expect(copy.name != original.name && copy.configuration == original.configuration)
        #expect(copy.fileSaveOptions == original.fileSaveOptions && copy.imageOptions == original.imageOptions)
        #expect(copy.urlSuffix == original.urlSuffix && copy.configuredPluginVersion == original.configuredPluginVersion)
        #expect(original.duplicate(existingNames: [copy.name]).name != copy.name)
    }

    @Test func subtitlesIncludeConfiguredHostsAndAvoidRedundantNames() throws {
        for id in ["custom-http", "lsky"] {
            let service = try #require(StorageService.presets.first { $0.id == id })
            let destination = Destination(name: "Photos", pluginID: service.pluginID, configuration: ["endpoint": "http://img.company.com/upload"])
            #expect(service.destinationSubtitle(for: destination, state: .ready) == "\(service.name) · img.company.com")
        }
        for id in ["imgur", "see"] {
            let service = try #require(StorageService.presets.first { $0.id == id })
            let destination = Destination(name: service.name, pluginID: service.pluginID)
            #expect(service.destinationSubtitle(for: destination, state: .ready) == ConfigurationState.ready.label)
        }
    }
}
