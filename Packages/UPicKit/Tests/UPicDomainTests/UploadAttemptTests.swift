import Foundation
import Testing
@testable import UPicDomain

struct UploadAttemptTests {
    @Test func legacyJobJSONWithoutAttemptDecodesUsingItsStableJobID() throws {
        let original = UploadJob(destination: Destination(name: "Legacy", pluginID: "test.legacy"),
            pluginVersion: "1.0.0", filename: "legacy.bin", stagedFileName: "legacy.bin", objectKey: "legacy.bin")
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        object.removeValue(forKey: "attemptID")
        let decoded = try JSONDecoder().decode(UploadJob.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded == original)
        #expect(decoded.attemptID == nil)
        #expect(decoded.executionAttemptID == original.id)
        var retry = decoded; retry.attemptID = UUID()
        let reopened = try JSONDecoder().decode(UploadJob.self, from: JSONEncoder().encode(retry))
        #expect(reopened == retry)
        #expect(reopened.executionAttemptID != original.executionAttemptID)
        #expect(reopened.id == original.id)
    }
}
