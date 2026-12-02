import Foundation
import Security
import Testing
import UPicData
import UPicDomain
@testable import UPicEngine

private func checkpointFixture() -> UploadCheckpoint {
    let context = PluginContext(config: ["bucket": "example"], secrets: ["secretKey": "fake-original-secret"],
        file: UploadFileInfo(name: "cat.png", size: 3, mimeType: "image/png", sha256: "abc-hash", md5: "abc-hash"),
        objectKey: "images/cat.png", now: Date(timeIntervalSince1970: 1_600_000_060))
    return UploadCheckpoint(prepared: PreparedUpload(url: "https://upload.example.com/objects/cat.png", method: "POST",
        headers: ["Authorization": "fake-signature-at-original-time"],
        body: UploadBody(kind: .multipart, fields: ["token": "fake-short-lived-token"], fileField: "file"),
        idempotent: false, expiresAt: 1_600_003_660, resultURL: "https://cdn.example.com/images/cat.png"), context: context)
}

@Test func checkpointRoundTripPreservesOriginalRequestAndTimeWithoutOriginalFileOrSecrets() throws {
    let original = checkpointFixture()
    let encoded = try JSONEncoder().encode(original)
    let restored = try JSONDecoder().decode(UploadCheckpoint.self, from: encoded)
    #expect(restored == original)
    #expect(restored.timestamp == "2020-09-13T12:27:40Z")
    #expect(restored.nowSeconds == 1_600_000_060)
    #expect(restored.prepared.headers["Authorization"] == "fake-signature-at-original-time")
    #expect(restored.prepared.body.fields?["token"] == "fake-short-lived-token")
    #expect(restored.prepared.expiresAt == 1_600_003_660)
    let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(Set(object.keys) == Set(["prepared", "file", "timestamp", "nowSeconds"]))
    let file = try #require(object["file"] as? [String: Any])
    #expect(Set(file.keys) == Set(["name", "size", "mimeType", "sha256", "md5"]))
    #expect(!String(decoding: encoded, as: UTF8.self).contains("fake-original-secret"))
}

@Test func checkpointKeychainNamespaceIsAlwaysLocalEvenWhenCredentialVaultSynchronizes() {
    let id = UUID()
    let store = UploadCheckpointStore(privateVault: CredentialVault(accessGroup: "test.shared.group", synchronizable: true, service: "test.credentials"))
    // Inspect the pure query builder. This test never invokes Security.framework
    // operations or accesses real Keychain contents.
    let query = store.baseQuery(id: id)
    #expect(query[kSecAttrService as String] as? String == "test.credentials.upload-checkpoints")
    #expect(query[kSecAttrAccessGroup as String] as? String == "test.shared.group")
    #expect(query[kSecAttrAccount as String] as? String == id.uuidString.lowercased())
    #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
    #expect(query[kSecValueData as String] == nil)
    #if os(macOS)
    #expect(query[kSecUseDataProtectionKeychain as String] as? Bool == true)
    #endif
}

@Test func checkpointIdentifierCannotBeReplacedWithoutExplicitRetryRemoval() throws {
    let store: any UploadCheckpointing = MemoryUploadCheckpointStore()
    let id = UUID(), original = checkpointFixture()
    #expect(try store.load(id: id) == nil)
    try store.save(original, id: id)
    try store.save(original, id: id)
    var resigned = original
    resigned.nowSeconds += 60
    resigned.prepared.headers["Authorization"] = "fake-new-signature"
    #expect(throws: UploadCheckpointError.immutableIdentifier) { try store.save(resigned, id: id) }
    #expect(try store.load(id: id) == original)
    try store.remove(id: id)
    #expect(try store.load(id: id) == nil)
    try store.save(resigned, id: id)
    #expect(try store.load(id: id) == resigned)
}

@Test func memoryCheckpointsNeverPersistAcrossInstancesAndConcurrentJobsDoNotOverwrite() async throws {
    let store = MemoryUploadCheckpointStore(), checkpoint = checkpointFixture()
    let ids = (0..<16).map { _ in UUID() }
    try await withThrowingTaskGroup(of: Void.self) { group in
        for id in ids { group.addTask { try store.save(checkpoint, id: id) } }
        try await group.waitForAll()
    }
    for id in ids { #expect(try store.load(id: id) == checkpoint) }
    let anotherProcess = MemoryUploadCheckpointStore()
    #expect(try anotherProcess.load(id: ids[0]) == nil)
}
