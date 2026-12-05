import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

@Suite(.serialized)
struct PluginPerformanceAndCachingTests {
    private func makeTempRoot(_ label: String = "perf") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("UPicPluginPerf-\(label)-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writePlugin(
        in root: URL,
        folder: String,
        id: String,
        version: String = "1.0.0",
        updateURL: String? = nil,
        script: String? = nil,
        capabilities: [String]? = nil,
        localizations: [String: [String: String]]? = nil
    ) throws -> URL {
        let dir = root.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let localePaths = localizations.map { Dictionary(uniqueKeysWithValues: $0.keys.map { ($0, "locales/\($0).json") }) }
        let hasLocales = localizations != nil
        var reqCaps = capabilities ?? []
        if hasLocales && !reqCaps.contains("metadata.localization") { reqCaps.append("metadata.localization") }
        let manifest = PluginManifest(
            id: id,
            name: "Plugin \(id)",
            version: version,
            sdkVersion: reqCaps.isEmpty ? 1 : 2,
            publisher: "uPic",
            description: "Inline description",
            entry: "plugin.js",
            updateURL: updateURL,
            allowedHosts: ["uploads.example.invalid", "api.example.invalid"],
            fields: [PluginField(id: "bucket", label: "Bucket", type: .text)],
            requiredCapabilities: reqCaps.isEmpty ? nil : reqCaps,
            defaultLocale: hasLocales ? "en" : nil,
            localizations: localePaths
        )
        try JSONEncoder().encode(manifest).write(to: dir.appendingPathComponent("manifest.json"))
        let body = script ?? """
        function prepareUpload(ctx) {
          return { url: 'https://uploads.example.invalid/put', method: 'PUT', headers: {}, body: { kind: 'file' }, idempotent: true };
        }
        function finishUpload(ctx) {
          return { url: 'https://cdn.example.invalid/' + ctx.objectKey };
        }
        """
        try Data(body.utf8).write(to: dir.appendingPathComponent("plugin.js"))
        if let localizations {
            let localesDir = dir.appendingPathComponent("locales", isDirectory: true)
            try FileManager.default.createDirectory(at: localesDir, withIntermediateDirectories: true)
            for (lang, messages) in localizations {
                try JSONEncoder().encode(messages).write(to: localesDir.appendingPathComponent("\(lang).json"))
            }
        }
        return dir
    }

    @Test func bundledBootstrapFastPathAndVerifiedCacheAvoidRedundantDirectoryWalks() async throws {
        let root = try makeTempRoot("bundled"); defer { try? FileManager.default.removeItem(at: root) }
        let sources = try (1...3).map { index in
            try writePlugin(
                in: root,
                folder: "bundled-\(index)",
                id: "test.bundled.\(index)",
                updateURL: "https://plugins.example.invalid/updates/test.bundled.\(index).json",
                localizations: ["en": ["plugin.name": "Bundled \(index)"]]
            )
        }
        let installed = root.appendingPathComponent("installed", isDirectory: true)
        _ = try PluginCatalog(rootDirectory: installed, bundledDirectories: sources)

        // Second launch with already-installed bundled packages must do only 1 full verification
        // per package during bootstrap and zero additional full reads across overview/package/auth calls.
        let reopened = try PluginCatalog(rootDirectory: installed, bundledDirectories: sources)
        let readsAfterBootstrap = await reopened.fullPackageReadCount
        #expect(readsAfterBootstrap == 3, "Expected exactly 1 verifiedSnapshot read per bundled package, got \(readsAfterBootstrap)")

        let ov = try await reopened.overview()
        #expect(ov.current.count == 3)
        #expect(ov.issues.isEmpty)
        for pkg in ov.current {
            _ = try await reopened.package(id: pkg.manifest.id)
            #expect(try await reopened.isTrusted(pkg))
            let auth = try await reopened.authorizedPackage(id: pkg.manifest.id)
            #expect(auth.package == pkg)
            #expect(auth.source.contains("prepareUpload"))
            _ = try await reopened.authorizedSource(for: pkg)
        }

        #expect(await reopened.fullPackageReadCount == readsAfterBootstrap, "Cached reads must not re-walk or re-hash unchanged packages")
        #expect(await reopened.verifiedCacheHitCount >= 15)
    }

    @Test func overviewPopulatesTrustedVersionKeysAutomaticUpdatesAndUpdateSources() async throws {
        let root = try makeTempRoot("overview"); defer { try? FileManager.default.removeItem(at: root) }
        let bundledSource = try writePlugin(
            in: root,
            folder: "src-bundled",
            id: "test.official",
            version: "1.0.0",
            updateURL: "https://plugins.example.invalid/updates/test.official.json"
        )
        let thirdPartySource = try writePlugin(
            in: root,
            folder: "src-thirdparty",
            id: "test.thirdparty",
            version: "1.0.0",
            updateURL: "https://plugins.example.invalid/updates/test.thirdparty.json"
        )
        let pendingSource = try writePlugin(
            in: root,
            folder: "src-thirdparty-v2",
            id: "test.thirdparty",
            version: "2.0.0",
            updateURL: "https://plugins.example.invalid/updates/test.thirdparty.json"
        )
        let disabledSource = try writePlugin(
            in: root,
            folder: "src-disabled",
            id: "test.disabled",
            version: "1.0.0"
        )

        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"), bundledDirectories: [bundledSource])
        let thirdPartyV1 = try await catalog.install(from: thirdPartySource, trust: true)
        let thirdPartyV2 = try await catalog.install(from: pendingSource, trust: false)
        let disabledPkg = try await catalog.install(from: disabledSource, trust: true)
        try await catalog.setEnabled(false, for: disabledPkg.manifest.id)

        let overview = try await catalog.overview()
        #expect(overview.trustedVersionKeys == Set([
            "test.official@1.0.0",
            "test.thirdparty@1.0.0",
            "test.disabled@1.0.0"
        ]))
        #expect(!overview.trustedVersionKeys.contains("test.thirdparty@2.0.0"))
        #expect(overview.pending == [thirdPartyV2])
        #expect(overview.disabled == [disabledPkg])
        #expect(overview.automaticUpdatesEnabledIDs == Set(["test.official"]))
        #expect(overview.updateSources["test.official"] == PluginUpdateSource(
            pluginID: "test.official",
            indexURL: "https://plugins.example.invalid/updates/test.official.json"
        ))
        #expect(overview.updateSources["test.thirdparty"] == PluginUpdateSource(
            pluginID: "test.thirdparty",
            indexURL: "https://plugins.example.invalid/updates/test.thirdparty.json"
        ))
        #expect(try await catalog.isTrusted(thirdPartyV1))
        #expect(try await !catalog.automaticUpdatesEnabled(for: thirdPartyV1.manifest.id))
    }

    @Test func verifiedCacheDetectsSameLengthByteOverwriteExtraFilesAndSymlinkTampering() async throws {
        let root = try makeTempRoot("tamper"); defer { try? FileManager.default.removeItem(at: root) }
        let script = "function prepareUpload(ctx) { return { url: 'https://uploads.example.invalid/a', method: 'PUT', headers: {}, body: { kind: 'file' }, idempotent: true }; }"
        let sourceA = try writePlugin(in: root, folder: "src-a", id: "test.tamper.a", script: script)
        let sourceB = try writePlugin(in: root, folder: "src-b", id: "test.tamper.b", script: script)
        let sourceC = try writePlugin(in: root, folder: "src-c", id: "test.tamper.c", script: script)

        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let pkgA = try await catalog.install(from: sourceA, trust: true)
        let pkgB = try await catalog.install(from: sourceB, trust: true)
        let pkgC = try await catalog.install(from: sourceC, trust: true)

        // Warm verified cache for all three packages.
        _ = try await catalog.overview()
        _ = try await catalog.authorizedPackage(id: pkgA.manifest.id)
        _ = try await catalog.authorizedPackage(id: pkgB.manifest.id)
        _ = try await catalog.authorizedPackage(id: pkgC.manifest.id)

        // 1. Same-length byte modification in place on pkgA.
        let modifiedScript = script.replacingOccurrences(of: "/a", with: "/z")
        #expect(modifiedScript.utf8.count == script.utf8.count)
        try Data(modifiedScript.utf8).write(to: pkgA.directory.appendingPathComponent("plugin.js"))
        await #expect(throws: PluginFailure.changedPackage) { try await catalog.authorizedPackage(id: pkgA.manifest.id) }
        await #expect(throws: PluginFailure.changedPackage) { try await catalog.isTrusted(pkgA) }

        // 2. Extra file dropped into pkgB directory.
        try Data("rogue".utf8).write(to: pkgB.directory.appendingPathComponent("extra.txt"))
        await #expect(throws: PluginFailure.changedPackage) { try await catalog.package(id: pkgB.manifest.id) }
        await #expect(throws: PluginFailure.changedPackage) { try await catalog.authorizedSource(for: pkgB) }

        // 3. Symlink replacement on pkgC script.
        let outside = root.appendingPathComponent("outside.js")
        try Data(script.utf8).write(to: outside)
        try FileManager.default.removeItem(at: pkgC.directory.appendingPathComponent("plugin.js"))
        try FileManager.default.createSymbolicLink(at: pkgC.directory.appendingPathComponent("plugin.js"), withDestinationURL: outside)
        await #expect(throws: (any Error).self) { try await catalog.authorizedPackage(id: pkgC.manifest.id) }

        let overview = try await catalog.overview()
        #expect(overview.trustedVersionKeys.isEmpty)
        #expect(overview.issues.count >= 3)
    }

    @Test func authorizedPackageEnforcesDisabledUntrustedPinnedAndMissingStates() async throws {
        let root = try makeTempRoot("authpkg"); defer { try? FileManager.default.removeItem(at: root) }
        let src = try writePlugin(in: root, folder: "src", id: "test.authpkg", version: "1.0.0")
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))

        await #expect(throws: PluginFailure.notInstalled) {
            try await catalog.authorizedPackage(id: "test.missing")
        }

        let installed = try await catalog.install(from: src, trust: false)
        await #expect(throws: PluginFailure.untrusted) {
            try await catalog.authorizedPackage(id: installed.manifest.id)
        }

        try await catalog.setTrusted(installed, trusted: true)
        let authorized = try await catalog.authorizedPackage(id: installed.manifest.id)
        #expect(authorized.package == installed)
        #expect(authorized.source.contains("prepareUpload"))

        try await catalog.setEnabled(false, for: installed.manifest.id)
        await #expect(throws: PluginFailure.disabled) {
            try await catalog.authorizedPackage(id: installed.manifest.id)
        }
        // Version-pinned execution still works while trusted, then fails when untrusted.
        let pinned = try await catalog.authorizedPackage(id: installed.manifest.id, version: "1.0.0")
        #expect(pinned.package == installed)

        try await catalog.setTrusted(installed, trusted: false)
        await #expect(throws: PluginFailure.untrusted) {
            try await catalog.authorizedPackage(id: installed.manifest.id, version: "1.0.0")
        }
    }

    @Test func catalogChangeEventsFiresOnMutationAndDarwinNotificationAndUnregistersOnCancel() async throws {
        let root = try makeTempRoot("events"); defer { try? FileManager.default.removeItem(at: root) }
        let src = try writePlugin(in: root, folder: "src", id: "test.events")
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let installed = try await catalog.install(from: src, trust: true)

        let counter = VoidSignalCounter()
        let stream = await catalog.catalogChangeEvents()
        let consumer = Task {
            for await _ in stream {
                counter.increment()
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(PluginCatalog.activeCatalogDarwinObserverCount >= 1)

        // In-process catalog mutation fires event.
        let beforeMutation = counter.count
        try await catalog.setAutomaticUpdates(for: installed.manifest.id, enabled: true)
        #expect(await counter.waitUntilExceeds(beforeMutation))

        // Direct Darwin notification fires event.
        try await Task.sleep(for: .milliseconds(30))
        let beforeDarwin = counter.count
        PluginCatalog.postCatalogChangedDarwinNotification()
        #expect(await counter.waitUntilExceeds(beforeDarwin, timeout: .seconds(2)))

        // Cancellation cleans up Darwin observer cleanly.
        consumer.cancel()
        await consumer.value
        try await Task.sleep(for: .milliseconds(20))
        #expect(PluginCatalog.activeCatalogDarwinObserverCount == 0)
    }

    @Test func quickJSFinishAndFinishDeletePreserveFlatPayloadParityWithUnicode() async throws {
        let root = try makeTempRoot("qjs-parity"); defer { try? FileManager.default.removeItem(at: root) }
        let script = """
        function prepareUpload(ctx) {
          return {
            url: 'https://uploads.example.invalid/' + encodeURIComponent(ctx.objectKey),
            method: 'PUT',
            headers: { 'X-File': ctx.file.sha256 },
            body: { kind: 'file' },
            idempotent: true,
            expiresAt: 1700003600,
            resultURL: 'https://cdn.example.invalid/' + encodeURIComponent(ctx.objectKey)
          };
        }
        function finishUpload(ctx) {
          if (ctx.config.bucket !== 'photos') throw new Error('bad config');
          if (ctx.secrets.key !== 'sec-1') throw new Error('bad secret');
          if (ctx.file.name !== '照片.png' || ctx.file.size !== 42 || ctx.file.mimeType !== 'image/png') throw new Error('bad file');
          if (ctx.file.sha256 !== 'sha-val' || ctx.file.md5 !== 'md5-val') throw new Error('bad hashes');
          if (ctx.objectKey !== 'dir/照片.png') throw new Error('bad key');
          if (ctx.nowSeconds !== 1700000000 || typeof ctx.timestamp !== 'string') throw new Error('bad time');
          if (ctx.prepared.method !== 'PUT' || ctx.prepared.expiresAt !== 1700003600) throw new Error('bad prepared');
          if (ctx.response.status !== 201 || ctx.response.headers.etag !== 'abc' || ctx.response.body !== '{"ok":true}') throw new Error('bad response');
          return { url: 'https://cdn.example.invalid/ok', remoteID: 'rid-42' };
        }
        function prepareDelete(ctx) {
          return {
            method: 'DELETE',
            url: 'https://api.example.invalid/items/' + ctx.record.remoteID,
            headers: { 'X-Auth': ctx.secrets.key },
            body: '{"confirm":true}'
          };
        }
        function finishDelete(ctx) {
          if (ctx.config.bucket !== 'photos' || ctx.secrets.key !== 'sec-1') throw new Error('bad delete auth');
          if (ctx.record.remoteKey !== 'dir/照片.png' || ctx.record.remoteID !== 'rid-42' || ctx.record.filename !== '照片.png') throw new Error('bad record');
          if (ctx.nowSeconds !== 1700000000 || typeof ctx.timestamp !== 'string') throw new Error('bad delete time');
          if (ctx.prepared.method !== 'DELETE' || ctx.prepared.body !== '{"confirm":true}') throw new Error('bad preparedDelete');
          if (ctx.response.status !== 200 || ctx.response.headers['x-req'] !== '9') throw new Error('bad delete response header');
          if (ctx.response.bodyText !== 'deleted-ok' || ctx.response.body !== 'deleted-ok') throw new Error('bad delete body aliases');
          return { deleted: true };
        }
        """
        let src = try writePlugin(
            in: root,
            folder: "parity",
            id: "test.qjs.parity",
            script: script,
            capabilities: ["object.delete"]
        )
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let plugin = try await catalog.install(from: src, trust: true)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let uploadContext = PluginContext(
            config: ["bucket": "photos"],
            secrets: ["key": "sec-1"],
            file: UploadFileInfo(name: "照片.png", size: 42, mimeType: "image/png", sha256: "sha-val", md5: "md5-val"),
            objectKey: "dir/照片.png",
            now: now
        )
        let prepared = try await runtime.prepare(plugin: plugin, context: uploadContext)
        let uploadResult = try await runtime.finish(
            plugin: plugin,
            context: uploadContext,
            prepared: prepared,
            response: PluginResponse(status: 201, headers: ["etag": "abc"], body: #"{"ok":true}"#)
        )
        #expect(uploadResult == UploadResult(url: "https://cdn.example.invalid/ok", remoteID: "rid-42"))

        let deleteContext = DeleteContext(
            config: ["bucket": "photos"],
            secrets: ["key": "sec-1"],
            record: DeleteRecordInfo(remoteKey: "dir/照片.png", remoteID: "rid-42",
                                     url: "https://cdn.example.invalid/ok", filename: "照片.png"),
            now: now
        )
        let preparedDelete = try await runtime.prepareDelete(plugin: plugin, context: deleteContext)
        let deleteResult = try await runtime.finishDelete(
            plugin: plugin,
            context: deleteContext,
            prepared: preparedDelete,
            response: PluginResponse(status: 200, headers: ["x-req": "9"], body: "deleted-ok")
        )
        #expect(deleteResult == DeleteResult(deleted: true))
    }

    @Test func sharedPackageDownloadDriverIsolatesConcurrentRequestsAndRedirects() async throws {
        SharedDriverStubProtocol.install { request in
            let name = request.url?.lastPathComponent ?? ""
            if name == "redirect-item" {
                let target = URL(string: "https://cdn.example.invalid/final-item")!
                let redirect = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
                                               headerFields: ["Location": target.absoluteString])!
                return .redirect(redirect, URLRequest(url: target))
            }
            if name == "missing" {
                let notFound = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                return .data(notFound, Data())
            }
            let payload = Data("payload:\(name)".utf8)
            let ok = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                     headerFields: ["Content-Length": "\(payload.count)"])!
            return .data(ok, payload)
        }
        defer { SharedDriverStubProtocol.reset() }

        let driver = PackageDownloadSessionDriver(
            protocolClasses: [SharedDriverStubProtocol.self],
            invalidateOnComplete: false
        )
        defer { driver.finishTasksAndInvalidate() }

        let results = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            for i in 0..<6 {
                group.addTask {
                    let url = URL(string: "https://plugins.example.invalid/item-\(i)")!
                    let data = try await PackageDownload.fetch(url, maximumBytes: 1024, driver: driver)
                    return (i, data)
                }
            }
            group.addTask {
                let url = URL(string: "https://plugins.example.invalid/redirect-item")!
                let data = try await PackageDownload.fetch(url, maximumBytes: 1024, driver: driver)
                return (99, data)
            }
            var map: [Int: Data] = [:]
            for try await (idx, data) in group { map[idx] = data }
            return map
        }

        for i in 0..<6 {
            #expect(results[i] == Data("payload:item-\(i)".utf8))
        }
        #expect(results[99] == Data("payload:final-item".utf8))

        await #expect(throws: (any Error).self) {
            _ = try await PackageDownload.fetch(
                URL(string: "https://plugins.example.invalid/missing")!,
                maximumBytes: 1024,
                driver: driver
            )
        }
    }

    @Test func localizedManifestCachingReturnsExactCopyAndReflectsCatalogOrManifestMutations() {
        let baseManifest = PluginManifest(
            id: "test.loc.cache",
            name: "Inline Name",
            version: "1.0.0",
            sdkVersion: 2,
            description: "Inline Desc",
            fields: [PluginField(id: "region", label: "Region", help: "Help")],
            requiredCapabilities: ["metadata.localization"],
            defaultLocale: "en",
            localizations: ["en": "locales/en.json", "zh-Hans": "locales/zh-Hans.json"]
        )
        let dir = URL(fileURLWithPath: "/tmp/loc-cache-fixture")
        let pkgV1 = PluginPackage(
            manifest: baseManifest,
            directory: dir,
            localizationCatalogs: [
                "en": ["plugin.name": "English Name", "fields.region.label": "Region EN"],
                "zh-Hans": ["plugin.name": "中文名称", "fields.region.label": "区域"]
            ]
        )

        #expect(pkgV1.localizedManifest(preferredLanguages: ["zh-CN"]).name == "中文名称")
        #expect(pkgV1.localizedManifest(preferredLanguages: ["zh-CN"]).fields[0].label == "区域")
        // Second call exercises cache hit.
        #expect(pkgV1.localizedManifest(preferredLanguages: ["zh-CN"]).name == "中文名称")
        #expect(pkgV1.localizedManifest(preferredLanguages: ["en-US"]).name == "English Name")
        // Traditional Chinese falls back to defaultLocale ("en"), never Simplified Chinese.
        #expect(pkgV1.localizedManifest(preferredLanguages: ["zh-TW"]).name == "English Name")

        // Mutated catalogs at the exact same id/version/directory must never return stale cached values.
        let pkgV2 = PluginPackage(
            manifest: baseManifest,
            directory: dir,
            localizationCatalogs: [
                "en": ["plugin.name": "Updated English"],
                "zh-Hans": ["plugin.name": "更新后的中文"]
            ]
        )
        #expect(pkgV2.localizedManifest(preferredLanguages: ["zh-CN"]).name == "更新后的中文")
        #expect(pkgV2.localizedManifest(preferredLanguages: ["en-US"]).name == "Updated English")
    }
}

private final class VoidSignalCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int { lock.withLock { value } }

    func increment() {
        lock.withLock { value += 1 }
    }

    func waitUntilExceeds(_ baseline: Int, timeout: Duration = .seconds(1)) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if count > baseline { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return count > baseline
    }
}

private final class SharedDriverStubProtocol: URLProtocol, @unchecked Sendable {
    enum Response {
        case data(HTTPURLResponse, Data)
        case redirect(HTTPURLResponse, URLRequest)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: ((URLRequest) -> Response)?

    static func install(_ block: @escaping (URLRequest) -> Response) {
        lock.withLock { handler = block }
    }

    static func reset() {
        lock.withLock { handler = nil }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.lock.withLock({ Self.handler }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        switch handler(request) {
        case let .data(response, data):
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
            client?.urlProtocolDidFinishLoading(self)
        case let .redirect(response, next):
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        }
    }

    override func stopLoading() {}
}
