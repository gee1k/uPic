import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

struct PluginRemoteDeleteAndBodyTests {
    private func makePackage(in root: URL, name: String = "pkg", manifest: PluginManifest, script: String) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(manifest).write(to: dir.appendingPathComponent("manifest.json"))
        try Data(script.utf8).write(to: dir.appendingPathComponent("plugin.js"))
        return dir
    }

    @Test func objectDeleteCapabilityRequiresProtocol2AndUpgradeApprovalAndExecutesInQuickJS() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicDeletePlugin-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(PluginHostCompatibility.supportedCapabilities.contains("object.delete"))

        let oldManifest = PluginManifest(id: "test.delete", name: "Delete Fixture", version: "1.0.0", sdkVersion: 2,
            allowedHosts: ["api.example.invalid"], requiredCapabilities: ["upload.naming"])
        var newManifest = oldManifest
        newManifest.version = "1.1.0"
        newManifest.requiredCapabilities = ["upload.naming", "object.delete"]
        #expect(!oldManifest.supportsRemoteDelete)
        #expect(newManifest.supportsRemoteDelete)
        #expect(PluginCatalog.requiresUpgradeApproval(from: oldManifest, to: newManifest))

        // Protocol 1 cannot declare object.delete
        var invalidV1 = oldManifest
        invalidV1.sdkVersion = 1
        invalidV1.requiredCapabilities = ["object.delete"]
        #expect(throws: (any Error).self) { try PackageValidation.manifest(invalidV1) }

        let script = """
        function prepareUpload(ctx) {
          return { url: 'https://api.example.invalid/upload', method: 'PUT', headers: {}, body: { kind: 'file' }, idempotent: true };
        }
        function finishUpload(ctx) {
          return { url: 'https://cdn.example.invalid/' + ctx.objectKey, remoteID: 'sha-123' };
        }
        function prepareDelete(ctx) {
          if (ctx.config.token !== undefined || ctx.secrets.token !== 'sec-xyz') {
            throw new Error('secrets leak');
          }
          return {
            method: 'DELETE',
            url: 'https://api.example.invalid/objects/' + encodeURIComponent(ctx.record.remoteKey),
            headers: { Authorization: 'Bearer ' + ctx.secrets.token, 'X-Timestamp': String(ctx.nowSeconds) },
            body: JSON.stringify({ sha: ctx.record.remoteID, message: 'delete ' + ctx.record.filename })
          };
        }
        function finishDelete(ctx) {
          if (ctx.response.status !== 200 || ctx.response.bodyText !== '{"ok":true}') {
            throw new Error('unexpected status');
          }
          return { deleted: true };
        }
        """

        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let deletePkgDir = try makePackage(in: root, name: "del", manifest: newManifest, script: script)
        let noDeletePkgDir = try makePackage(in: root, name: "nodel", manifest: oldManifest, script: script)

        let deletePlugin = try await catalog.install(from: deletePkgDir)
        let noDeletePlugin = try await catalog.install(from: noDeletePkgDir, trust: true)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let context = DeleteContext(
            config: ["bucket": "demo"],
            secrets: ["token": "sec-xyz"],
            record: DeleteRecordInfo(remoteKey: "2026/12/03/photo.jpg", remoteID: "sha-123",
                                     url: "https://cdn.example.invalid/2026/12/03/photo.jpg", filename: "photo.jpg"),
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )

        // Untrusted plugin is rejected
        await #expect(throws: PluginFailure.untrusted) {
            try await runtime.prepareDelete(plugin: deletePlugin, context: context)
        }
        // Plugin without object.delete capability is rejected
        await #expect(throws: PluginFailure.unsupportedCapabilities(["object.delete"])) {
            try await runtime.prepareDelete(plugin: noDeletePlugin, context: context)
        }

        try await catalog.setTrusted(deletePlugin, trusted: true)
        let prepared = try await runtime.prepareDelete(plugin: deletePlugin, context: context)
        #expect(prepared.method == "DELETE")
        #expect(prepared.url == "https://api.example.invalid/objects/2026%2F12%2F03%2Fphoto.jpg")
        #expect(prepared.headers["Authorization"] == "Bearer sec-xyz")
        #expect(prepared.headers["X-Timestamp"] == "1700000000")
        #expect(prepared.body?.contains("sha-123") == true)

        let result = try await runtime.finishDelete(
            plugin: deletePlugin,
            context: context,
            prepared: prepared,
            response: PluginResponse(status: 200, headers: ["content-type": "application/json"], body: #"{"ok":true}"#)
        )
        #expect(result == DeleteResult(deleted: true))
    }

    @Test func networkPolicyValidatesDeleteRequestsJsonBase64AndWebDAVPreflight() throws {
        let manifest = PluginManifest(id: "test.policy", name: "Policy Fixture", version: "1.0.0", sdkVersion: 2,
            allowedHosts: ["api.example.invalid"], endpointFields: ["endpoint"],
            fields: [.init(id: "endpoint", label: "Endpoint", type: .text)],
            requiredCapabilities: ["object.delete"])
        let package = PluginPackage(manifest: manifest, directory: FileManager.default.temporaryDirectory)
        let config = ["endpoint": "https://dav.example.invalid/root"]

        // Valid DELETE and POST delete requests
        try PluginNetworkPolicy.validate(
            PreparedDelete(method: "DELETE", url: "https://dav.example.invalid/root/a.png", headers: ["Authorization": "Basic abc"]),
            plugin: package, configuration: config)
        try PluginNetworkPolicy.validate(
            PreparedDelete(method: "POST", url: "https://api.example.invalid/delete/entry", headers: [:], body: "{}"),
            plugin: package, configuration: config)

        // Rejected delete methods, hosts, headers, and oversized body
        #expect(throws: PluginFailure.invalidRequest) {
            try PluginNetworkPolicy.validate(PreparedDelete(method: "GET", url: "https://api.example.invalid/a"),
                                             plugin: package, configuration: config)
        }
        #expect(throws: PluginFailure.networkDenied) {
            try PluginNetworkPolicy.validate(PreparedDelete(method: "DELETE", url: "https://evil.example.invalid/a"),
                                             plugin: package, configuration: config)
        }
        #expect(throws: PluginFailure.invalidRequest) {
            try PluginNetworkPolicy.validate(PreparedDelete(method: "DELETE", url: "https://api.example.invalid/a",
                                                            headers: ["Cookie": "session=1"]),
                                             plugin: package, configuration: config)
        }
        #expect(throws: PluginFailure.resourceLimit) {
            try PluginNetworkPolicy.validate(PreparedDelete(method: "DELETE", url: "https://api.example.invalid/a",
                                                            body: String(repeating: "x", count: 1024 * 1024 + 1)),
                                             plugin: package, configuration: config)
        }

        // Valid json-base64 upload body
        let jsonUpload = PreparedUpload(url: "https://api.example.invalid/contents/a.png", method: "PUT",
            headers: ["Authorization": "Bearer tok"],
            body: UploadBody(kind: .jsonBase64, fields: ["message": "upload", "branch": "main"], fileField: "content"))
        try PluginNetworkPolicy.validate(jsonUpload, plugin: package, configuration: config)

        // Reject json-base64 with missing fileField
        var invalidJSON = jsonUpload
        invalidJSON.body.fileField = ""
        #expect(throws: PluginFailure.invalidRequest) {
            try PluginNetworkPolicy.validate(invalidJSON, plugin: package, configuration: config)
        }

        // Valid WebDAV MKCOL preflight
        let webdavUpload = PreparedUpload(url: "https://dav.example.invalid/root/2026/12/a.png", method: "PUT",
            headers: ["Authorization": "Basic abc"], body: UploadBody(kind: .file),
            preflight: [
                PreparedPreflightRequest(method: "MKCOL", url: "https://dav.example.invalid/root/2026/", headers: ["Authorization": "Basic abc"]),
                PreparedPreflightRequest(method: "MKCOL", url: "https://dav.example.invalid/root/2026/12/", headers: ["Authorization": "Basic abc"])
            ])
        try PluginNetworkPolicy.validate(webdavUpload, plugin: package, configuration: config)

        // Reject non-MKCOL preflight, unauthorized host, and > 16 preflight steps
        var badMethod = webdavUpload
        badMethod.preflight = [PreparedPreflightRequest(method: "DELETE", url: "https://dav.example.invalid/root/2026/")]
        #expect(throws: PluginFailure.invalidRequest) {
            try PluginNetworkPolicy.validate(badMethod, plugin: package, configuration: config)
        }
        var badHost = webdavUpload
        badHost.preflight = [PreparedPreflightRequest(method: "MKCOL", url: "https://evil.example.invalid/2026/")]
        #expect(throws: PluginFailure.networkDenied) {
            try PluginNetworkPolicy.validate(badHost, plugin: package, configuration: config)
        }
        var tooMany = webdavUpload
        tooMany.preflight = (0..<17).map {
            PreparedPreflightRequest(method: "MKCOL", url: "https://dav.example.invalid/root/d\($0)/")
        }
        #expect(throws: PluginFailure.invalidRequest) {
            try PluginNetworkPolicy.validate(tooMany, plugin: package, configuration: config)
        }
    }
}
