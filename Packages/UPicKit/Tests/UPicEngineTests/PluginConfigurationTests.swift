import Foundation
import UPicLocalization
import Testing
import UPicDomain
@testable import UPicEngine

struct PluginConfigurationTests {
    private let manifest = PluginManifest(id: "test.configuration", name: "Test", fields: [
        .init(id: "endpoint", label: "上传地址", required: true),
        .init(id: "region", label: "区域", required: true, defaultValue: "default-region"),
        .init(id: "token", label: "访问凭据", type: .secret, required: true),
        .init(id: "session", label: "临时令牌", type: .secret)
    ])

    @Test func unifiedConfigurationSeparatesSecretsWithoutChangingTheirBytes() throws {
        let input = ["endpoint": "https://storage.example.com", "token": "  synthetic token\n",
                     "session": "temporary-token", "allowInsecureHTTP": "false"]
        let resolved = try PluginConfiguration(input, manifest: manifest)
        #expect(resolved.secrets == ["token": "  synthetic token\n", "session": "temporary-token"])
        #expect(resolved.values == ["endpoint": "https://storage.example.com", "region": "default-region", "allowInsecureHTTP": "false"])
        #expect(Set(resolved.values.keys).isDisjoint(with: resolved.secrets.keys))
        #expect(input["region"] == nil)
    }

    @Test func missingOrBlankRequiredSecretFailsBeforeNetworkAdmission() {
        for token in [nil, "", " \n\t"] as [String?] {
            var values = ["endpoint": "https://storage.example.com"]
            values["token"] = token
            #expect(throws: (any Error).self) { try PluginConfiguration(values, manifest: manifest) }
        }
    }

    @Test func manifestCannotSupplyARequiredCredentialAsAFieldDefault() {
        let manifest = PluginManifest(id: "test.configuration", name: "Test", fields: [
            .init(id: "token", label: "访问凭据", type: .secret, required: true, defaultValue: "not-user-configuration")
        ])
        #expect(throws: (any Error).self) { try PluginConfiguration([:], manifest: manifest) }
    }

    @Test func missingFieldErrorUsesPluginDisplayLabelButValidationKeepsRawDefaultsAndSecrets() throws {
        var display = manifest
        display.fields[0].label = "Endpoint 100% %@ {filename}"
        display.fields[1].defaultValue = "display-only-default"
        display.fields[2].type = .text
        #expect(throws: UPicError.self) {
            do { _ = try PluginConfiguration([:], manifest: manifest, displayManifest: display) }
            catch {
                #expect(error.localizedDescription == L10n.tr("请在存储服务配置中填写：\(display.fields[0].label)"))
                throw error
            }
        }
        let values = try PluginConfiguration(["endpoint": "https://storage.example.com", "token": "private-value"],
                                             manifest: manifest, displayManifest: display)
        #expect(values.values["region"] == "default-region")
        #expect(values.values["token"] == nil)
        #expect(values.secrets["token"] == "private-value")
    }
}
