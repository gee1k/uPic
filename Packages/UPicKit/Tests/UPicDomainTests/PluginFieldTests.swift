import Foundation
import Testing
import UPicDomain

struct PluginFieldTests {
    @Test func oldABIFieldDecodesWithoutCredentialRole() throws {
        let bytes = Data(#"{"id":"accessKey","label":"ID","type":"secret","required":true}"#.utf8)
        let field = try JSONDecoder().decode(PluginField.self, from: bytes)
        #expect(field.credentialRole == nil)
        #expect(field.type == .secret)
    }

    @Test func arbitraryIdentifierRemainsSecretThroughManifestRoundTrip() throws {
        let bytes = Data(#"{"id":"vendorAccountHandle","label":"Access ID","type":"secret","required":true,"credentialRole":"identifier"}"#.utf8)
        let field = try JSONDecoder().decode(PluginField.self, from: bytes)
        #expect(field.credentialRole == .identifier)
        #expect(field.type == .secret)
        #expect(try JSONDecoder().decode(PluginField.self, from: JSONEncoder().encode(field)) == field)
    }

    @Test func unknownRoleCannotSilentlySelectDifferentInputSemantics() {
        let bytes = Data(#"{"id":"token","label":"Token","type":"secret","required":true,"credentialRole":"oneTimeCode"}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(PluginField.self, from: bytes) }
    }
}
