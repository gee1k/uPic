#if os(macOS)
import Foundation
import Testing
import UPicAutomation
import UPicEngine
@testable import UPicUI

@MainActor
struct MacAutomationControllerTests {
    @Test(.timeLimit(.minutes(1)))
    func latestServerTransitionWinsAndOccupiedPortIsReported() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("uPic-automation-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try AppModel(directory: root.appendingPathComponent("library"), allowsCloudSync: false,
                                 checkpoints: MemoryUploadCheckpointStore())
        let connectionFile = root.appendingPathComponent("connection.json")
        func connection() throws -> AutomationConnectionInfo {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(AutomationConnectionInfo.self, from: Data(contentsOf: connectionFile))
        }

        let store = AutomationStore(directory: root.appendingPathComponent("store"), connectionFileURL: connectionFile)
        try store.saveConfiguration(.init(enabled: true, port: 0))
        let controller = MacAutomationController(store: store)
        controller.attach(model: model)
        defer { controller.stopForTermination() }
        for _ in 0..<5 {
            await Task.yield()
            controller.setEnabled(false)
            controller.setEnabled(true)
        }
        await controller.serverTask?.value
        let originalPort = try #require(controller.boundPort)
        #expect(controller.isRunning)
        #expect(try connection().port == originalPort)
        #expect(try connection().enabled)

        // Hold another loopback port for the full duration of the change.
        let otherStore = AutomationStore(directory: root.appendingPathComponent("other"))
        try otherStore.saveConfiguration(.init(enabled: true, port: 0))
        let other = MacAutomationController(store: otherStore)
        other.attach(model: model)
        defer { other.stopForTermination() }
        await other.serverTask?.value
        let occupied = try #require(other.boundPort)
        controller.updatePort(occupied)
        await controller.serverTask?.value
        let fallback = try #require(controller.boundPort)
        #expect(fallback != occupied)
        #expect(controller.lastError?.contains(String(occupied)) == true)
        #expect(controller.lastError?.contains(String(fallback)) == true)
        #expect(try connection().port == fallback)
        #expect(store.configuration().port == fallback)
        let health = try #require(URL(string: "http://127.0.0.1:\(fallback)/v1/health"))
        let (_, response) = try await URLSession.shared.data(from: health)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)

        // Supersede the port change synchronously, before it can publish a new fallback.
        controller.updatePort(occupied)
        controller.setEnabled(false)
        await controller.serverTask?.value
        #expect(!controller.isRunning)
        #expect(controller.boundPort == nil)
        #expect(!controller.configuration.enabled)
        #expect(controller.configuration.port == occupied)
        #expect(try !connection().enabled)
        #expect(try connection().token == nil)
        await other.stopServer()
    }
}
#endif
