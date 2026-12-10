import Foundation
import Testing
import UPicDomain
import UPicEngine
@testable import UPicPlugins

@Suite(.serialized) struct PluginUploadStepsTests {
    private var repository: URL {
        var url = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }

    private func makeFileInfo() -> UploadFileInfo {
        UploadFileInfo(
            name: "sample.png",
            size: 128,
            mimeType: "image/png",
            sha256: String(repeating: "a", count: 64),
            md5: String(repeating: "b", count: 32)
        )
    }

    @Test func officialImgurRefreshTokenAndAlbumFindOrCreateRunEndToEndInQuickJS() async throws {
        let imgurDir = repository.appendingPathComponent("OfficialPlugins/imgur", isDirectory: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-imgur-steps-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        let catalog = try PluginCatalog(rootDirectory: root, bundledDirectories: [imgurDir])
        let plugin = try await catalog.package(id: "app.upic.imgur")
        #expect(plugin.manifest.version == "1.1.0")
        #expect(plugin.manifest.supportsUploadSteps)

        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let baseContext = PluginContext(
            config: [
                "authMode": "refreshToken",
                "albumMode": "title",
                "album": "PicOne 上传记录",
                "albumPrivacy": "public",
            ],
            secrets: [
                "clientID": "cid-123",
                "clientSecret": "csec-456",
                "refreshToken": "rtok-789",
            ],
            file: makeFileInfo(),
            objectKey: "2026/sample.png"
        )

        // Scenario 1: refresh token -> list albums (miss) -> create album -> upload with new album ID.
        actor Recorder {
            var requests: [(method: String, url: String, auth: String?, body: String?)] = []
            func append(_ request: URLRequest) {
                let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
                requests.append((
                    request.httpMethod ?? "",
                    request.url?.absoluteString ?? "",
                    request.value(forHTTPHeaderField: "Authorization"),
                    body
                ))
            }
        }
        let recorder = Recorder()
        let preparedCreated = try await PluginUploadStepper.prepare(
            plugin: plugin,
            context: baseContext,
            runtime: runtime,
            authorize: { try await catalog.requireExecutionAuthorization(for: plugin) },
            send: { request in
                await recorder.append(request)
                switch request.url?.path {
                case "/oauth2/token":
                    return PluginResponse(status: 200, body: #"{"access_token":"fresh-token-1","token_type":"bearer"}"#)
                case "/3/account/me/albums":
                    return PluginResponse(status: 200, body: #"{"success":true,"data":[{"id":"other","title":"Other"}]}"#)
                case "/3/album":
                    return PluginResponse(status: 200, body: #"{"success":true,"data":{"id":"createdAlbum77"}}"#)
                default:
                    return PluginResponse(status: 404, body: "{}")
                }
            }
        )

        let recorded = await recorder.requests
        #expect(recorded.count == 3)
        #expect(recorded[0].method == "POST")
        #expect(recorded[0].url == "https://api.imgur.com/oauth2/token")
        #expect(recorded[0].body?.contains("grant_type=refresh_token") == true)
        #expect(recorded[1].method == "GET")
        #expect(recorded[1].url == "https://api.imgur.com/3/account/me/albums")
        #expect(recorded[1].auth == "Bearer fresh-token-1")
        #expect(recorded[2].method == "POST")
        #expect(recorded[2].url == "https://api.imgur.com/3/album")
        #expect(recorded[2].body?.contains("privacy=public") == true)

        #expect(preparedCreated.url == "https://api.imgur.com/3/image")
        #expect(preparedCreated.headers["Authorization"] == "Bearer fresh-token-1")
        #expect(preparedCreated.body.fields?["album"] == "createdAlbum77")

        let finish = try await runtime.finish(
            plugin: plugin,
            context: baseContext,
            prepared: preparedCreated,
            response: PluginResponse(status: 200, body: #"{"success":true,"data":{"id":"img99","link":"https://i.imgur.com/img99.png"}}"#)
        )
        #expect(finish.url == "https://i.imgur.com/img99.png")
        #expect(finish.remoteID == "img99")

        // Scenario 2: refresh token -> list albums (hit) -> upload directly without creating a duplicate album.
        let hitRecorder = Recorder()
        let preparedExisting = try await PluginUploadStepper.prepare(
            plugin: plugin,
            context: baseContext,
            runtime: runtime,
            authorize: { try await catalog.requireExecutionAuthorization(for: plugin) },
            send: { request in
                await hitRecorder.append(request)
                if request.url?.path == "/oauth2/token" {
                    return PluginResponse(status: 200, body: #"{"access_token":"fresh-token-2"}"#)
                }
                return PluginResponse(status: 200, body: #"{"success":true,"data":[{"id":"existingAlb88","title":"PicOne 上传记录"}]}"#)
            }
        )
        #expect(await hitRecorder.requests.count == 2)
        #expect(preparedExisting.headers["Authorization"] == "Bearer fresh-token-2")
        #expect(preparedExisting.body.fields?["album"] == "existingAlb88")
    }

    @Test func uploadStepsFailClosedWithoutCapabilityOnDisallowedHostAndWhenExceedingLimit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-steps-security-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        func installSynthetic(id: String, capabilities: [String]?, script: String) async throws -> (PluginCatalog, PluginPackage) {
            let dir = root.appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let manifest = PluginManifest(
                id: id,
                name: id,
                version: "1.0.0",
                sdkVersion: 2,
                publisher: "Test",
                description: "Synthetic step test",
                entry: "plugin.js",
                allowedHosts: ["api.allowed.example"],
                endpointFields: [],
                fields: [],
                requiredCapabilities: capabilities
            )
            try JSONEncoder().encode(manifest).write(to: dir.appendingPathComponent("manifest.json"))
            try Data(script.utf8).write(to: dir.appendingPathComponent("plugin.js"))
            let catalog = try PluginCatalog(
                rootDirectory: root.appendingPathComponent("catalog-\(id)", isDirectory: true),
                bundledDirectories: [dir]
            )
            let pkg = try await catalog.package(id: id)
            return (catalog, pkg)
        }

        let ctx = PluginContext(config: [:], secrets: [:], file: makeFileInfo(), objectKey: "a.png")

        // 1. Missing upload.steps capability must fail closed.
        let (noCapCatalog, noCapPkg) = try await installSynthetic(
            id: "com.test.nocap",
            capabilities: [],
            script: """
            globalThis.prepareUpload = function() {
              return { nextRequest: { method: "POST", url: "https://api.allowed.example/token", headers: {} } };
            };
            globalThis.finishUpload = function() { return { url: "https://api.allowed.example/a.png" }; };
            """
        )
        let noCapRuntime = QuickJSPluginRuntime(catalog: noCapCatalog)
        await #expect(throws: PluginFailure.unsupportedCapabilities(["upload.steps"])) {
            _ = try await noCapRuntime.prepareStep(plugin: noCapPkg, context: ctx)
        }

        // 2. Disallowed host in nextRequest must fail closed with networkDenied.
        let (badHostCatalog, badHostPkg) = try await installSynthetic(
            id: "com.test.badhost",
            capabilities: ["upload.steps"],
            script: """
            globalThis.prepareUpload = function() {
              return { nextRequest: { method: "POST", url: "https://evil.example/steal", headers: {} } };
            };
            globalThis.finishUpload = function() { return { url: "https://api.allowed.example/a.png" }; };
            """
        )
        let badHostRuntime = QuickJSPluginRuntime(catalog: badHostCatalog)
        await #expect(throws: PluginFailure.networkDenied) {
            _ = try await badHostRuntime.prepareStep(plugin: badHostPkg, context: ctx)
        }

        // 3. Infinite step loop must terminate cleanly with resourceLimit at maxSteps.
        let (loopCatalog, loopPkg) = try await installSynthetic(
            id: "com.test.loop",
            capabilities: ["upload.steps"],
            script: """
            globalThis.prepareUpload = function() {
              return { nextRequest: { method: "GET", url: "https://api.allowed.example/loop", headers: {} }, state: "again" };
            };
            globalThis.finishUpload = function() { return { url: "https://api.allowed.example/a.png" }; };
            """
        )
        let loopRuntime = QuickJSPluginRuntime(catalog: loopCatalog)
        await #expect(throws: PluginFailure.resourceLimit) {
            _ = try await PluginUploadStepper.prepare(
                plugin: loopPkg,
                context: ctx,
                runtime: loopRuntime,
                authorize: {},
                send: { _ in PluginResponse(status: 200, body: "{}") }
            )
        }
    }
}
