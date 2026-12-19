#if os(macOS)
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import UPicDomain
@testable import UPicEngine
@testable import UPicLocalization
@testable import UPicPlugins
@testable import UPicUI

private final class TestUploadLoopbackServer: @unchecked Sendable {
    let pid: pid_t
    let origin: String
    private var reaped = false

    struct Event: Decodable, Sendable {
        var method: String
        var path: String
        var authorization: String?
        var contentType: String?
        var bodyBase64: String

        var bodyData: Data { Data(base64Encoded: bodyBase64) ?? Data() }
        var bodyText: String { String(decoding: bodyData, as: UTF8.self) }
    }

    init(root: URL) async throws {
        let script = root.appendingPathComponent("test_upload_loopback.py")
        let ready = root.appendingPathComponent("ready.json")
        let stderrLog = root.appendingPathComponent("stderr.log")
        let pythonCode = #"""
import argparse, base64, json, socketserver, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

class Server(ThreadingHTTPServer):
    daemon_threads = True
    def __init__(self):
        super().__init__(("127.0.0.1", 0), Handler)
        self.events = []
    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        host, port = self.server_address[:2]
        self.server_name = host
        self.server_port = port

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def address_string(self): return self.client_address[0]
    def log_message(self, *_): pass

    def reply(self, status, obj, extra_headers=None):
        data = json.dumps(obj).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)
        self.close_connection = True

    def record(self):
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length) if length > 0 else b""
        self.server.events.append({
            "method": self.command,
            "path": self.path,
            "authorization": self.headers.get("Authorization"),
            "contentType": self.headers.get("Content-Type"),
            "bodyBase64": base64.b64encode(raw).decode("ascii"),
        })
        return raw

    def do_GET(self):
        if self.path == "/events":
            self.reply(200, self.server.events)
        else:
            self.reply(404, {"error": "not found"})

    def do_MKCOL(self):
        self.record()
        self.reply(201, {"created": True})

    def do_PUT(self):
        self.record()
        if self.path.startswith("/status/"):
            parts = self.path.split("/")
            code = int(parts[2])
            if 300 <= code < 400:
                self.reply(code, {"redirect": True}, extra_headers={"Location": "http://127.0.0.1:1/redirected"})
            else:
                self.reply(code, {"error": f"http {code}"})
        elif self.path.startswith("/slow/"):
            time.sleep(10)
            self.reply(200, {"url": "https://cdn.example.invalid" + self.path, "sha": "slow-sha"})
        else:
            self.reply(200, {"url": "https://cdn.example.invalid" + self.path, "sha": "sha-test-123"})

    def do_POST(self):
        self.record()
        if self.path.startswith("/status/"):
            code = int(self.path.split("/")[2])
            self.reply(code, {"error": f"http {code}"})
        elif self.path == "/site/api/v1/upload":
            self.reply(200, {"status": True, "data": {"url": "http://cdn.example.invalid/pixel.png", "key": "pixel"}})
        else:
            self.reply(200, {"url": "https://cdn.example.invalid/uploaded/pixel.png"})

    def do_DELETE(self):
        self.record()
        if self.path.startswith("/reject-delete/"):
            self.reply(403, {"error": "delete forbidden"})
        elif self.path == "/site/api/v1/images/pixel":
            self.reply(200, {"status": True})
        else:
            self.reply(200, {"deleted": True})

parser = argparse.ArgumentParser()
parser.add_argument("--ready-file", required=True)
args = parser.parse_args()
server = Server()
tmp = Path(args.ready_file).with_suffix(".tmp")
tmp.write_text(json.dumps({"origin": f"http://127.0.0.1:{server.server_port}"}))
tmp.replace(Path(args.ready_file))
server.serve_forever(poll_interval=0.05)
"""#
        try Data(pythonCode.utf8).write(to: script)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, stderrLog.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        var emptyMask = sigset_t()
        sigemptyset(&emptyMask)
        posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
        posix_spawnattr_setsigmask(&attributes, &emptyMask)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var arguments: [UnsafeMutablePointer<CChar>?] = []
        for argument in ["/usr/bin/env", "python3", script.path, "--ready-file", ready.path] {
            arguments.append(strdup(argument))
        }
        arguments.append(nil)
        defer { for argument in arguments { free(argument) } }

        let inherited = ProcessInfo.processInfo.environment
        let path = inherited["PATH"] ?? "/usr/bin:/bin:/opt/homebrew/bin"
        var environmentValues = ["PATH=" + path, "PYTHONIOENCODING=utf-8", "PYTHONDONTWRITEBYTECODE=1"]
        for key in ["HOME", "TMPDIR", "DEVELOPER_DIR"] {
            if let value = inherited[key] { environmentValues.append("\(key)=\(value)") }
        }
        var environment: [UnsafeMutablePointer<CChar>?] = []
        for value in environmentValues {
            environment.append(strdup(value))
        }
        environment.append(nil)
        defer { for value in environment { free(value) } }

        var child: pid_t = 0
        let status = posix_spawn(&child, "/usr/bin/env", &actions, &attributes, &arguments, &environment)
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO) }
        self.pid = child

        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !FileManager.default.fileExists(atPath: ready.path) {
            var waitStatus: Int32 = 0
            if waitpid(child, &waitStatus, WNOHANG) == child {
                reaped = true
                let stderr = ((try? String(contentsOf: stderrLog, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                throw UPicError.message("Loopback server exited early (\(waitStatus)): \(stderr)")
            }
            guard ContinuousClock.now < deadline else {
                kill(child, SIGKILL)
                _ = waitpid(child, &waitStatus, 0)
                reaped = true
                throw UPicError.message("Loopback server startup timeout")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        struct Ready: Decodable { var origin: String }
        self.origin = try JSONDecoder().decode(Ready.self, from: Data(contentsOf: ready)).origin
    }

    func events() async throws -> [Event] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: origin + "/events")!)
        return try JSONDecoder().decode([Event].self, from: data)
    }

    func stop() {
        guard !reaped else { return }
        kill(pid, SIGTERM)
        var status: Int32 = 0
        for _ in 0..<50 {
            if waitpid(pid, &status, WNOHANG) == pid { reaped = true; return }
            usleep(10_000)
        }
        kill(pid, SIGKILL)
        _ = waitpid(pid, &status, 0)
        reaped = true
    }
}

@Suite("DestinationTestUploader", .serialized)
struct DestinationTestUploaderTests {
    private func installPlugin(
        catalog: PluginCatalog,
        root: URL,
        manifest: PluginManifest,
        script: String,
        trust: Bool = true
    ) async throws -> PluginPackage {
        let dir = root.appendingPathComponent("pkg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(manifest).write(to: dir.appendingPathComponent("manifest.json"))
        try Data(script.utf8).write(to: dir.appendingPathComponent("plugin.js"))
        return try await catalog.install(from: dir, trust: trust)
    }

    @Test func samplePNGDataDecodesAsValid1x1PNG() throws {
        let source = try #require(CGImageSourceCreateWithData(DestinationTestUploader.samplePNGData as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 1)
        #expect(image.height == 1)
    }

    @MainActor @Test func officialMinIOUsesTypedHTTPOriginForTestUploadAndCleanup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicMinIO-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try await TestUploadLoopbackServer(root: root)
        defer { server.stop() }
        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"),
                                        bundledDirectories: [repository.appendingPathComponent("OfficialPlugins/s3")])
        let plugin = try await catalog.package(id: "app.upic.s3")
        let composer = try #require(plugin.manifest.presets?.first { $0.id == "minio" }?.endpointComposer)
        let parts = ["apiAddress": server.origin, "storageBucket": "photos"]
        let endpoint = try PluginEndpointComposerEngine.compose(composer: composer, partValues: parts, fieldValues: [:])
        #expect(endpoint == server.origin + "/photos")
        #expect(PluginEndpointComposerEngine.previewURL(composer: composer, partValues: parts, fieldValues: [:]) == endpoint)
        #expect(PluginEndpointComposerEngine.decompose(endpoint: endpoint, composer: composer)?.partValues == parts)
        _ = try DestinationEditor.validateAddress(endpoint, fieldID: "endpoint", label: "上传地址")
        let draft = Destination(name: "MinIO", pluginID: plugin.manifest.id, configuration: [
            "endpoint": endpoint, "publicBaseURL": endpoint, "region": "us-east-1",
            "accessKey": "test-access", "secretKey": "test-secret"
        ], fileSaveOptions: FileSaveOptions(directoryMode: .root, nameMode: .original))
        let outcome = try await DestinationTestUploader(catalog: catalog).testUpload(destination: draft, plugin: plugin)
        #expect(outcome.cleanup == .cleanedUp)
        #expect(outcome.uploadedURL == endpoint + "/" + outcome.objectKey)
        let events = try await server.events()
        #expect(events.map(\.method) == ["PUT", "DELETE"])
        #expect(events.allSatisfy { $0.path == "/photos/" + outcome.objectKey })
        #expect(events.allSatisfy { $0.authorization?.hasPrefix("AWS4-HMAC-SHA256 ") == true })
        #expect(events.first?.bodyData == DestinationTestUploader.samplePNGData)
    }

    @Test(arguments: ["webdav", "custom-http", "lsky", "oss", "cos"])
    func officialPluginsSendRequestsToConfiguredHTTPServer(slug: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicHTTP-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try await TestUploadLoopbackServer(root: root)
        defer { server.stop() }
        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"),
                                        bundledDirectories: [repository.appendingPathComponent("OfficialPlugins/\(slug)")])
        let plugin = try await catalog.package(id: "app.upic.\(slug)")
        let config: [String: String]
        switch slug {
        case "webdav":
            config = ["endpoint": server.origin + "/dav", "publicBaseURL": server.origin + "/dav",
                      "username": "test", "password": "test"]
        case "custom-http":
            config = ["endpoint": server.origin + "/upload?path=a%2Fb", "responseURLTemplate": "url"]
        case "lsky":
            config = ["endpoint": server.origin + "/site", "token": "test"]
        default:
            config = ["endpoint": server.origin, "publicBaseURL": server.origin, "bucket": "photos",
                      "accessKey": "test", "secretKey": "test"]
        }
        let draft = Destination(name: slug, pluginID: plugin.manifest.id, configuration: config,
                                fileSaveOptions: FileSaveOptions(directoryMode: .root, nameMode: .original))
        let outcome = try await DestinationTestUploader(catalog: catalog).testUpload(destination: draft, plugin: plugin)
        let events = try await server.events()
        #expect(outcome.cleanup == (slug == "custom-http" ? .notSupported : .cleanedUp))
        switch slug {
        case "custom-http":
            #expect(events.map(\.method) == ["POST"])
            #expect(events.first?.path == "/upload?path=a%2Fb")
        case "lsky":
            #expect(events.map(\.method) == ["POST", "DELETE"])
            #expect(events.map(\.path) == ["/site/api/v1/upload", "/site/api/v1/images/pixel"])
        default:
            #expect(events.map(\.method) == ["PUT", "DELETE"])
            #expect(events.allSatisfy { $0.path == (slug == "webdav" ? "/dav/" : "/") + outcome.objectKey })
            #expect(events.first?.bodyData == DestinationTestUploader.samplePNGData)
        }
    }

    @Test func successWithRemoteDeleteAutomaticallyCleansUpTestFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicDestTest-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try await TestUploadLoopbackServer(root: root); defer { server.stop() }

        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"))
        let manifest = PluginManifest(
            id: "test.dest-delete", name: "Delete Capable", version: "1.0.0", sdkVersion: 2,
            publisher: "Tests", description: "Test", endpointFields: ["endpoint"],
            fields: [
                .init(id: "endpoint", label: "Endpoint", required: true),
                .init(id: "token", label: "Token", type: .secret, required: true)
            ],
            requiredCapabilities: ["upload.naming", "object.delete"],
            fileSaveCapability: .objectKey
        )
        let script = #"""
        function prepareUpload(ctx) {
          return {
            url: ctx.config.endpoint + '/upload/' + ctx.objectKey,
            method: 'PUT',
            headers: { Authorization: 'Bearer ' + ctx.secrets.token, 'Content-Type': ctx.file.mimeType },
            body: { kind: 'file' },
            idempotent: true
          };
        }
        function finishUpload(ctx) {
          if (ctx.response.status !== 200) throw new Error('HTTP ' + ctx.response.status);
          var data = JSON.parse(ctx.response.body);
          return { url: data.url, remoteID: data.sha };
        }
        function prepareDelete(ctx) {
          var prefix = ctx.config.deletePrefix || '/delete/';
          return {
            method: 'DELETE',
            url: ctx.config.endpoint + prefix + encodeURIComponent(ctx.record.remoteKey),
            headers: { Authorization: 'Bearer ' + ctx.secrets.token, 'Content-Type': 'application/json' },
            body: JSON.stringify({ sha: ctx.record.remoteID, filename: ctx.record.filename })
          };
        }
        function finishDelete(ctx) {
          if (ctx.response.status !== 200) throw new Error('HTTP ' + ctx.response.status);
          return { deleted: JSON.parse(ctx.response.bodyText).deleted === true };
        }
        """#
        let pkg = try await installPlugin(catalog: catalog, root: root, manifest: manifest, script: script)

        let draft = Destination(
            name: "Unsaved Draft",
            pluginID: pkg.manifest.id,
            configuration: ["endpoint": server.origin, "token": "draft-secret"],
            fileSaveOptions: FileSaveOptions(directoryMode: .root, nameMode: .original)
        )

        let uploader = DestinationTestUploader(catalog: catalog)
        let outcome = try await uploader.testUpload(destination: draft, plugin: pkg)

        #expect(outcome.cleanup == .cleanedUp)
        #expect(outcome.remoteID == "sha-test-123")
        #expect(outcome.objectKey.hasPrefix("upic-test-"))
        #expect(outcome.objectKey.hasSuffix(".png"))
        #expect(outcome.statusMessage.hasPrefix(L10n.tr("测试上传成功，已自动清理测试文件。")))
        #expect(outcome.statusMessage.contains(outcome.displayURL))

        let events = try await server.events()
        #expect(events.count == 2)
        #expect(events[0].method == "PUT")
        #expect(events[0].authorization == "Bearer draft-secret")
        #expect(events[0].bodyData == DestinationTestUploader.samplePNGData)
        #expect(events[1].method == "DELETE")
        #expect(events[1].authorization == "Bearer draft-secret")
        #expect(events[1].bodyText.contains("sha-test-123"))
    }

    @Test func successWithoutRemoteDeleteSupportReturnsDisplayURLWithSuffix() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicDestNoDel-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try await TestUploadLoopbackServer(root: root); defer { server.stop() }

        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"))
        let manifest = PluginManifest(
            id: "test.dest-nodelete", name: "Upload Only", version: "1.0.0", sdkVersion: 2,
            publisher: "Tests", description: "Test", endpointFields: ["endpoint"],
            fields: [
                .init(id: "endpoint", label: "Endpoint", required: true),
                .init(id: "apiKey", label: "API Key", type: .secret, required: true)
            ]
        )
        let script = #"""
        function prepareUpload(ctx) {
          return {
            url: ctx.config.endpoint + '/multipart',
            method: 'POST',
            headers: { Authorization: ctx.secrets.apiKey },
            body: { kind: 'multipart', fileField: 'file', fields: { source: 'test' } },
            idempotent: false
          };
        }
        function finishUpload(ctx) {
          if (ctx.response.status !== 200) throw new Error('HTTP ' + ctx.response.status);
          var data = JSON.parse(ctx.response.body);
          return { url: data.url };
        }
        """#
        let pkg = try await installPlugin(catalog: catalog, root: root, manifest: manifest, script: script)

        let draft = Destination(
            name: "S.EE Style",
            pluginID: pkg.manifest.id,
            configuration: ["endpoint": server.origin, "apiKey": "key-xyz"],
            urlSuffix: "?style=thumb"
        )

        let outcome = try await DestinationTestUploader(catalog: catalog).testUpload(destination: draft, plugin: pkg)
        #expect(outcome.cleanup == .notSupported)
        #expect(outcome.uploadedURL == "https://cdn.example.invalid/uploaded/pixel.png")
        #expect(outcome.displayURL == "https://cdn.example.invalid/uploaded/pixel.png?style=thumb")
        #expect(outcome.statusMessage.contains(outcome.displayURL))

        let events = try await server.events()
        #expect(events.count == 1)
        #expect(events[0].method == "POST")
        #expect(events[0].contentType?.hasPrefix("multipart/form-data; boundary=uPic-") == true)
        #expect(events[0].bodyText.contains("name=\"file\""))
        #expect(events[0].bodyData.range(of: DestinationTestUploader.samplePNGData) != nil)
    }

    @Test func jsonBase64AndPreflightMKCOLWorkEndToEnd() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicDestPreflight-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try await TestUploadLoopbackServer(root: root); defer { server.stop() }

        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"))
        let manifest = PluginManifest(
            id: "test.dest-json-dav", name: "JSON & Preflight", version: "1.0.0", sdkVersion: 2,
            publisher: "Tests", description: "Test", endpointFields: ["endpoint"],
            fields: [
                .init(id: "endpoint", label: "Endpoint", required: true),
                .init(id: "token", label: "Token", type: .secret, required: true)
            ]
        )
        let script = #"""
        function prepareUpload(ctx) {
          return {
            url: ctx.config.endpoint + '/repo/dir/file.png',
            method: 'PUT',
            headers: { Authorization: 'Bearer ' + ctx.secrets.token },
            body: { kind: 'json-base64', fileField: 'content', fields: { branch: 'main' } },
            idempotent: true,
            preflight: [
              { method: 'MKCOL', url: ctx.config.endpoint + '/repo/dir/', headers: { Authorization: 'Bearer ' + ctx.secrets.token } }
            ]
          };
        }
        function finishUpload(ctx) {
          if (ctx.response.status !== 200) throw new Error('HTTP ' + ctx.response.status);
          var data = JSON.parse(ctx.response.body);
          return { url: data.url, remoteID: data.sha };
        }
        """#
        let pkg = try await installPlugin(catalog: catalog, root: root, manifest: manifest, script: script)

        let draft = Destination(
            name: "JSON + MKCOL",
            pluginID: pkg.manifest.id,
            configuration: ["endpoint": server.origin, "token": "tok"]
        )

        let outcome = try await DestinationTestUploader(catalog: catalog).testUpload(destination: draft, plugin: pkg)
        #expect(outcome.cleanup == .notSupported)

        let events = try await server.events()
        #expect(events.map(\.method) == ["MKCOL", "PUT"])
        let bodyJSON = try #require(JSONSerialization.jsonObject(with: events[1].bodyData) as? [String: String])
        #expect(bodyJSON["branch"] == "main")
        #expect(Data(base64Encoded: try #require(bodyJSON["content"])) == DestinationTestUploader.samplePNGData)
    }

    @Test func failedRemoteCleanupStillReportsUploadSuccessWithURL() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicDestCleanupFail-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try await TestUploadLoopbackServer(root: root); defer { server.stop() }

        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"))
        let manifest = PluginManifest(
            id: "test.dest-cleanup-fail", name: "Cleanup Fail", version: "1.0.0", sdkVersion: 2,
            publisher: "Tests", description: "Test", endpointFields: ["endpoint"],
            fields: [
                .init(id: "endpoint", label: "Endpoint", required: true),
                .init(id: "token", label: "Token", type: .secret, required: true)
            ],
            requiredCapabilities: ["object.delete"]
        )
        let script = #"""
        function prepareUpload(ctx) {
          return {
            url: ctx.config.endpoint + '/upload/test.png',
            method: 'PUT',
            headers: { Authorization: 'Bearer ' + ctx.secrets.token },
            body: { kind: 'file' },
            idempotent: true
          };
        }
        function finishUpload(ctx) {
          var data = JSON.parse(ctx.response.body);
          return { url: data.url, remoteID: data.sha };
        }
        function prepareDelete(ctx) {
          return {
            method: 'DELETE',
            url: ctx.config.endpoint + '/reject-delete/' + ctx.record.remoteID,
            headers: { Authorization: 'Bearer ' + ctx.secrets.token }
          };
        }
        function finishDelete(ctx) {
          if (ctx.response.status !== 200) throw new Error('HTTP ' + ctx.response.status);
          return { deleted: true };
        }
        """#
        let pkg = try await installPlugin(catalog: catalog, root: root, manifest: manifest, script: script)

        let draft = Destination(
            name: "Write Only Token",
            pluginID: pkg.manifest.id,
            configuration: ["endpoint": server.origin, "token": "write-only"]
        )

        let outcome = try await DestinationTestUploader(catalog: catalog).testUpload(destination: draft, plugin: pkg)
        guard case .failed(let reason) = outcome.cleanup else {
            Issue.record("Expected cleanup failure, got \(outcome.cleanup)")
            return
        }
        #expect(reason.contains("HTTP 403"))
        #expect(outcome.statusMessage.contains(reason))
        #expect(outcome.statusMessage.contains(outcome.displayURL))
    }

    @Test func httpErrorsAndRedirectsReportClearLocalizedDiagnostics() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicDestHTTP-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try await TestUploadLoopbackServer(root: root); defer { server.stop() }

        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"))
        let manifest = PluginManifest(
            id: "test.dest-http", name: "HTTP Errors", version: "1.0.0", sdkVersion: 2,
            publisher: "Tests", description: "Test", endpointFields: ["endpoint"],
            fields: [
                .init(id: "endpoint", label: "Endpoint", required: true),
                .init(id: "statusCode", label: "Status", required: true)
            ]
        )
        let script = #"""
        function prepareUpload(ctx) {
          return {
            url: ctx.config.endpoint + '/status/' + ctx.config.statusCode,
            method: 'PUT',
            headers: {},
            body: { kind: 'file' },
            idempotent: true
          };
        }
        function finishUpload(ctx) {
          if (ctx.response.status < 200 || ctx.response.status >= 300) throw new Error('HTTP ' + ctx.response.status);
          return { url: 'https://cdn.example.invalid/ok.png' };
        }
        """#
        let pkg = try await installPlugin(catalog: catalog, root: root, manifest: manifest, script: script)
        let uploader = DestinationTestUploader(catalog: catalog)

        for code in [401, 403, 404, 302, 500] {
            let draft = Destination(
                name: "HTTP \(code)",
                pluginID: pkg.manifest.id,
                configuration: ["endpoint": server.origin, "statusCode": "\(code)"]
            )
            do {
                _ = try await uploader.testUpload(destination: draft, plugin: pkg)
                Issue.record("Expected HTTP \(code) to fail")
            } catch {
                #expect(error.localizedDescription.contains("HTTP \(code)"))
            }
        }
    }

    @Test func untrustedAndDisabledPluginsAreBlockedBeforeAnyNetworkCall() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicDestAuth-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"))
        let manifest = PluginManifest(
            id: "test.dest-auth", name: "Untrusted Plugin", version: "1.0.0", sdkVersion: 2,
            publisher: "Third Party", description: "Test", endpointFields: ["endpoint"],
            fields: [.init(id: "endpoint", label: "Endpoint", required: true)]
        )
        let script = #"""
        function prepareUpload(ctx) {
          return { url: ctx.config.endpoint + '/put', method: 'PUT', headers: {}, body: { kind: 'file' }, idempotent: true };
        }
        function finishUpload(ctx) { return { url: 'https://cdn.example.invalid/ok.png' }; }
        """#
        let pkg = try await installPlugin(catalog: catalog, root: root, manifest: manifest, script: script, trust: false)

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            var count: Int { lock.withLock { value } }
        }
        let networkCalls = Counter()
        let uploader = DestinationTestUploader(catalog: catalog) { _, _ in
            networkCalls.increment()
            return PluginResponse(status: 200, body: "{}")
        }
        let draft = Destination(
            name: "Untrusted",
            pluginID: pkg.manifest.id,
            configuration: ["endpoint": "https://storage.example.invalid"]
        )

        await #expect(throws: PluginFailure.untrusted) {
            try await uploader.testUpload(destination: draft, plugin: pkg)
        }
        #expect(networkCalls.count == 0)

        try await catalog.setTrusted(pkg, trusted: true)
        try await catalog.setEnabled(false, for: pkg.manifest.id)

        await #expect(throws: PluginFailure.disabled) {
            try await uploader.testUpload(destination: draft, plugin: pkg)
        }
        #expect(networkCalls.count == 0)
    }

    @Test func cancellingInFlightTestUploadStopsPromptlyWithCancellationError() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicDestCancel-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try await TestUploadLoopbackServer(root: root); defer { server.stop() }

        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"))
        let manifest = PluginManifest(
            id: "test.dest-cancel", name: "Slow Plugin", version: "1.0.0", sdkVersion: 2,
            publisher: "Tests", description: "Test", endpointFields: ["endpoint"],
            fields: [.init(id: "endpoint", label: "Endpoint", required: true)]
        )
        let script = #"""
        function prepareUpload(ctx) {
          return { url: ctx.config.endpoint + '/slow/test.png', method: 'PUT', headers: {}, body: { kind: 'file' }, idempotent: true };
        }
        function finishUpload(ctx) { return { url: 'https://cdn.example.invalid/slow.png' }; }
        """#
        let pkg = try await installPlugin(catalog: catalog, root: root, manifest: manifest, script: script)
        let draft = Destination(
            name: "Slow",
            pluginID: pkg.manifest.id,
            configuration: ["endpoint": server.origin]
        )

        let uploader = DestinationTestUploader(catalog: catalog)
        let started = ContinuousClock.now
        let task = Task {
            try await uploader.testUpload(destination: draft, plugin: pkg)
        }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        let elapsed = ContinuousClock.now - started
        #expect(elapsed < .seconds(3))
    }

    @Test func staticCustomNameTemplateUsesUniqueTestFilenameInUserDirectory() throws {
        let testID = UUID(uuidString: "12345678-90AB-CDEF-1234-567890ABCDEF")!
        let shortID = "12345678"
        let sourceFilename = "upic-test-\(shortID).png"
        let date = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01T00:00:00Z
        let options = FileSaveOptions(
            directoryMode: .custom,
            nameMode: .custom,
            directoryTemplate: "blog/{year}",
            nameTemplate: "cover"
        )

        let resolved = try DestinationTestUploader.resolveTestLocation(
            options: options,
            capability: .objectKey,
            sourceFilename: sourceFilename,
            shortID: shortID,
            testID: testID,
            date: date,
            timeZone: TimeZone(secondsFromGMT: 0)!,
            contentMD5: FileSaveRule.sampleContentMD5
        )
        #expect(resolved.objectKey == "blog/2026/upic-test-12345678.png")
        #expect(resolved.filename == "upic-test-12345678.png")
    }
}
#endif
