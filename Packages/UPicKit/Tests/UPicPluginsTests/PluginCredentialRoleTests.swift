import Testing
import UPicDomain
@testable import UPicPlugins

@Test func credentialRolesRequireSecretFieldsAndChangesRequireUpgradeReview() throws {
    let field = PluginField(id: "vendorAccountHandle", label: "Access ID", type: .secret, credentialRole: .identifier)
    let manifest = PluginManifest(id: "test.credential-role", name: "Fixture", fields: [field])
    try PackageValidation.manifest(manifest)
    var publicField = manifest
    publicField.fields[0].type = .text
    #expect(throws: (any Error).self) { try PackageValidation.manifest(publicField) }
    var changed = manifest
    changed.fields[0].credentialRole = .secret
    #expect(PluginCatalog.requiresUpgradeApproval(from: manifest, to: changed))
    var legacy = manifest
    legacy.fields[0].credentialRole = nil
    try PackageValidation.manifest(legacy)
    #expect(PluginCatalog.requiresUpgradeApproval(from: legacy, to: manifest))
}
