#if os(macOS)
import Foundation
import Darwin
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import UPicDomain
import UPicData
import UPicPlugins
@testable import UPicEngine

private final class InlineLoopbackServer: @unchecked Sendable {
    let pid: pid_t
    let origin: String
    private var reaped = false

    struct Event: Decodable, Sendable {
        var method: String
        var path: String
        var authorization: String?
        var contentType: String?
        var bodyText: String
    }

    init(root: URL) async throws {
        let script = root.appendingPathComponent("loopback.py")
        let ready = root.appendingPathComponent("ready.json")
        let stderrLog = root.appendingPathComponent("stderr.log")
        let pythonCode = #"""
import argparse, json, socketserver
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

class Server(ThreadingHTTPServer):
    daemon_threads = True
    def __init__(self):
        super().__init__(("127.0.0.1", 0), Handler)
        self.events = []
    def server_bind(self):
        # Skip HTTPServer.server_bind()'s socket.getfqdn("127.0.0.1") reverse DNS lookup,
        # which can stall for 10-35s on macOS CI runners.
        socketserver.TCPServer.server_bind(self)
        host, port = self.server_address[:2]
        self.server_name = host
        self.server_port = port

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def address_string(self): return self.client_address[0]
    def log_message(self, *_): pass

    def reply(self, status, obj):
        data = json.dumps(obj).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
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
            "bodyText": raw.decode("utf-8", errors="replace"),
        })
        return raw

    def do_GET(self):
        if self.path == "/events":
            self.reply(200, self.server.events)
        else:
            self.reply(404, {"error": "not found"})

    def do_MKCOL(self):
        self.record()
        if self.path.startswith("/forbidden"):
            self.reply(403, {"error": "forbidden"})
        elif self.path.endswith("/existing/"):
            self.reply(405, {"error": "already exists"})
        else:
            self.reply(201, {"created": True})

    def do_PUT(self):
        self.record()
        self.reply(200, {"url": "https://cdn.example.invalid" + self.path, "sha": "blob-sha-999"})

    def do_POST(self):
        self.record()
        if self.path == "/delete-fail":
            self.reply(403, {"error": "denied"})
        else:
            self.reply(200, {"deleted": True})

    def do_DELETE(self):
        self.record()
        if self.path.startswith("/reject"):
            self.reply(403, {"error": "denied"})
        elif self.path.startswith("/false"):
            self.reply(200, {"deleted": False})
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
                let stderr = ((try? String(contentsOf: stderrLog, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let message = stderr.isEmpty ? "Loopback server startup timeout" : "Loopback server startup timeout: \(stderr)"
                throw UPicError.message(message)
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

@Suite(.serialized)
struct RemoteDeleteAndExtendedUploadTests {
    private func texturedPNG(at url: URL) throws {
        let w = 160, h = 120
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let pixels = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4
            pixels[i] = UInt8((x * 73 + y * 11) % 256)
            pixels[i + 1] = UInt8((x * 7 + y * 97) % 256)
            pixels[i + 2] = UInt8((x * 53 + y * 29) % 256)
            pixels[i + 3] = 255
        } }
        let image = try #require(ctx.makeImage())
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        #expect(CGImageDestinationFinalize(writer))
    }

    private func waitForTerminal(_ id: UUID, store: LibraryStore) async throws -> UploadJob {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < deadline {
            if let job = try await store.snapshot().jobs.first(where: { $0.id == id }), job.state.isTerminal { return job }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw UPicError.message("Timeout waiting for terminal job")
    }

    @Test func endToEndCompressionSavingsEnhancedNamingAndRemoteObjectDelete() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicExtUpload-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try await InlineLoopbackServer(root: root); defer { server.stop() }

        let store = try LibraryStore(directory: root.appendingPathComponent("library"))
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"))
        let pkgDir = root.appendingPathComponent("pkg-delete")
        try FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)

        let manifest = PluginManifest(
            id: "test.ext-delete", name: "Extended Delete Fixture", version: "1.0.0", sdkVersion: 2,
            publisher: "Tests", description: "Test", endpointFields: ["endpoint"],
            fields: [
                .init(id: "endpoint", label: "Endpoint", required: true),
                .init(id: "token", label: "Token", type: .secret, required: true)
            ],
            requiredCapabilities: ["upload.naming", "object.delete"],
            fileSaveCapability: .objectKey
        )
        try JSONEncoder().encode(manifest).write(to: pkgDir.appendingPathComponent("manifest.json"))
        let script = #"""
        function prepareUpload(ctx) {
          return {
            url: ctx.config.endpoint + '/upload/' + ctx.objectKey,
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
          var prefix = ctx.config.deletePrefix || '/objects/';
          return {
            method: 'DELETE',
            url: ctx.config.endpoint + prefix + encodeURIComponent(ctx.record.remoteKey),
            headers: { Authorization: 'Bearer ' + ctx.secrets.token, 'Content-Type': 'application/json' },
            body: JSON.stringify({ sha: ctx.record.remoteID, filename: ctx.record.filename })
          };
        }
        function finishDelete(ctx) {
          if (ctx.response.status !== 200) throw new Error('HTTP ' + ctx.response.status);
          var parsed = JSON.parse(ctx.response.bodyText);
          return { deleted: parsed.deleted === true };
        }
        """#
        try Data(script.utf8).write(to: pkgDir.appendingPathComponent("plugin.js"))
        let pkg = try await catalog.install(from: pkgDir, trust: true)
        let transfer = try NativeTransfer(directory: root.appendingPathComponent("receipts"))
        let coordinator = UploadCoordinator(store: store, catalog: catalog,
            runtime: QuickJSPluginRuntime(catalog: catalog), transfer: transfer)

        let source = root.appendingPathComponent("photo.png")
        try texturedPNG(at: source)
        let originalSize = Int64(try Data(contentsOf: source).count)

        var destination = Destination(
            name: "Delete Target",
            pluginID: pkg.manifest.id,
            configuration: ["endpoint": server.origin, "allowInsecureHTTP": "true", "token": "synthetic-secret"],
            imageOptions: ImageOptions(jpegQuality: 0.2, outputFormat: .jpeg),
            fileSaveOptions: FileSaveOptions(directoryMode: .custom, nameMode: .custom,
                                             directoryTemplate: "ts-{timestamp}",
                                             nameTemplate: "{shortid}-{md5}")
        )
        try await store.saveDestination(destination)
        destination = try #require(await store.snapshot().destinations.first { $0.id == destination.id })

        let jobID = try #require(await coordinator.enqueue(files: [source], destination: destination).first)
        let finishedJob = try await waitForTerminal(jobID, store: store)
        #expect(finishedJob.state == .succeeded)
        #expect(finishedJob.originalByteCount == originalSize)
        let uploadedSize = try #require(finishedJob.uploadedByteCount)
        #expect(uploadedSize > 0 && uploadedSize < originalSize)
        #expect(finishedJob.objectKey.hasPrefix("ts-"))
        #expect(finishedJob.objectKey.contains(jobID.uuidString.lowercased().prefix(8)))
        #expect(finishedJob.objectKey.hasSuffix(".jpg"))

        let record = try #require(await store.snapshot().records.first { $0.id == jobID })
        #expect(record.originalByteCount == originalSize)
        #expect(record.uploadedByteCount == uploadedSize)
        #expect(record.remoteKey == finishedJob.objectKey)
        #expect(record.remoteID == "blob-sha-999")

        // Remote delete capability & execution
        #expect(await coordinator.canDeleteRemoteObject(for: record) == true)
        try await coordinator.deleteRemoteObject(for: record)

        let events = try await server.events()
        let deleteEvent = try #require(events.last)
        #expect(deleteEvent.method == "DELETE")
        #expect(deleteEvent.authorization == "Bearer synthetic-secret")
        #expect(deleteEvent.bodyText.contains("blob-sha-999"))
        // Local record must remain until caller deletes it from LibraryStore
        #expect(try await store.snapshot().records.contains { $0.id == record.id })

        // Legacy record (remoteKey == nil, remoteID != nil) still eligible for remote delete
        var legacyRecord = record
        legacyRecord.remoteKey = nil
        #expect(await coordinator.canDeleteRemoteObject(for: legacyRecord) == true)
        try await coordinator.deleteRemoteObject(for: legacyRecord)

        // Record missing or blank remoteKey and remoteID cannot delete
        var unkeyedRecord = record
        unkeyedRecord.remoteKey = nil
        unkeyedRecord.remoteID = nil
        #expect(await coordinator.canDeleteRemoteObject(for: unkeyedRecord) == false)

        var blankKeyRecord = record
        blankKeyRecord.remoteKey = "   "
        blankKeyRecord.remoteID = ""
        #expect(await coordinator.canDeleteRemoteObject(for: blankKeyRecord) == false)
        await #expect(throws: UPicError.self) {
            try await coordinator.deleteRemoteObject(for: blankKeyRecord)
        }

        // Remote delete HTTP 403 error surfaces cleanly
        destination.configuration["deletePrefix"] = "/reject/"
        try await store.saveDestination(destination)
        await #expect(throws: UPicError.self) {
            try await coordinator.deleteRemoteObject(for: record)
        }

        // Remote delete returning { deleted: false } fails cleanly
        destination.configuration["deletePrefix"] = "/false/"
        try await store.saveDestination(destination)
        await #expect(throws: UPicError.self) {
            try await coordinator.deleteRemoteObject(for: record)
        }

        // Untrusted plugin returns false for canDeleteRemoteObject
        try await catalog.setTrusted(pkg, trusted: false)
        #expect(await coordinator.canDeleteRemoteObject(for: record) == false)
    }

    @Test func jsonBase64AndWebDAVMKCOLPreflightWorkEndToEnd() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicBodyPreflight-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try await InlineLoopbackServer(root: root); defer { server.stop() }

        let store = try LibraryStore(directory: root.appendingPathComponent("library"))
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"))
        let transfer = try NativeTransfer(directory: root.appendingPathComponent("receipts"))
        let coordinator = UploadCoordinator(store: store, catalog: catalog,
            runtime: QuickJSPluginRuntime(catalog: catalog), transfer: transfer)

        let pkgDir = root.appendingPathComponent("pkg-multi")
        try FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)
        let manifest = PluginManifest(
            id: "test.json-preflight", name: "JSON & Preflight Fixture", version: "1.0.0", sdkVersion: 2,
            publisher: "Tests", description: "Test", endpointFields: ["endpoint"],
            fields: [
                .init(id: "endpoint", label: "Endpoint", required: true),
                .init(id: "token", label: "Token", type: .secret, required: true)
            ]
        )
        try JSONEncoder().encode(manifest).write(to: pkgDir.appendingPathComponent("manifest.json"))
        let script = #"""
        function prepareUpload(ctx) {
          if (ctx.config.mode === 'json') {
            return {
              url: ctx.config.endpoint + '/contents/file.bin',
              method: 'PUT',
              headers: { Authorization: 'Bearer ' + ctx.secrets.token },
              body: { kind: 'json-base64', fileField: 'content', fields: { message: 'add file', branch: 'main' } },
              idempotent: true
            };
          }
          var prefix = ctx.config.preflightPrefix || '/dav';
          return {
            url: ctx.config.endpoint + prefix + '/existing/newdir/file.bin',
            method: 'PUT',
            headers: { Authorization: 'Basic ' + ctx.secrets.token },
            body: { kind: 'file' },
            idempotent: true,
            preflight: [
              { method: 'MKCOL', url: ctx.config.endpoint + prefix + '/existing/', headers: { Authorization: 'Basic ' + ctx.secrets.token } },
              { method: 'MKCOL', url: ctx.config.endpoint + prefix + '/existing/newdir/', headers: { Authorization: 'Basic ' + ctx.secrets.token } }
            ]
          };
        }
        function finishUpload(ctx) {
          var data = JSON.parse(ctx.response.body);
          return { url: data.url, remoteID: data.sha };
        }
        """#
        try Data(script.utf8).write(to: pkgDir.appendingPathComponent("plugin.js"))
        _ = try await catalog.install(from: pkgDir, trust: true)

        let source = root.appendingPathComponent("sample.bin")
        let payload = Data([0, 1, 2, 255, 42, 99, 128])
        try payload.write(to: source)

        // 1. json-base64 upload
        var jsonDest = Destination(name: "JSON", pluginID: manifest.id,
            configuration: ["endpoint": server.origin, "allowInsecureHTTP": "true", "token": "tok-1", "mode": "json"])
        try await store.saveDestination(jsonDest)
        jsonDest = try #require(await store.snapshot().destinations.first { $0.id == jsonDest.id })

        let jsonJobID = try #require(await coordinator.enqueue(files: [source], destination: jsonDest).first)
        #expect(try await waitForTerminal(jsonJobID, store: store).state == .succeeded)
        let jsonEvent = try #require(await server.events().last)
        #expect(jsonEvent.contentType == "application/json")
        let bodyObj = try #require(JSONSerialization.jsonObject(with: Data(jsonEvent.bodyText.utf8)) as? [String: String])
        #expect(bodyObj["branch"] == "main")
        #expect(bodyObj["message"] == "add file")
        let b64Content = try #require(bodyObj["content"])
        #expect(Data(base64Encoded: b64Content) == payload)

        // 2. WebDAV MKCOL preflight + PUT (tolerating 405 already-exists & 201 created)
        var davDest = Destination(name: "WebDAV", pluginID: manifest.id,
            configuration: ["endpoint": server.origin, "allowInsecureHTTP": "true", "token": "basic-1", "mode": "dav"])
        try await store.saveDestination(davDest)
        davDest = try #require(await store.snapshot().destinations.first { $0.id == davDest.id })

        let davJobID = try #require(await coordinator.enqueue(files: [source], destination: davDest).first)
        #expect(try await waitForTerminal(davJobID, store: store).state == .succeeded)
        let davEvents = Array(try await server.events().suffix(3))
        #expect(davEvents.map(\.method) == ["MKCOL", "MKCOL", "PUT"])
        #expect(davEvents.map(\.path) == ["/dav/existing/", "/dav/existing/newdir/", "/dav/existing/newdir/file.bin"])

        // 3. Failing MKCOL preflight marks job .failed (not .uncertain) and never sends PUT
        var badDav = Destination(name: "Bad WebDAV", pluginID: manifest.id,
            configuration: ["endpoint": server.origin, "allowInsecureHTTP": "true", "token": "basic-1", "mode": "dav", "preflightPrefix": "/forbidden"])
        try await store.saveDestination(badDav)
        badDav = try #require(await store.snapshot().destinations.first { $0.id == badDav.id })

        let countBefore = try await server.events().count
        let badJobID = try #require(await coordinator.enqueue(files: [source], destination: badDav).first)
        let badResult = try await waitForTerminal(badJobID, store: store)
        #expect(badResult.state == .failed)
        let newEvents = Array(try await server.events().dropFirst(countBefore))
        #expect(newEvents.map(\.method) == ["MKCOL"])
    }
}
#endif
