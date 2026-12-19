import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

@Suite(.serialized) struct OfficialPluginUpdateTests {
    private static let officialUpdateBaseURL = "https://plugins.upic.svend.cc/updates/"
    private static let githubReleaseBaseURL = "https://github.com/gee1k/uPic/releases/download/plugins-v1.0.1/"
    private static let githubAssetBaseURL = "https://objects.githubusercontent.com/github-production-release-asset/"
    private static let expectedSlugs: [(slug: String, id: String, version: String)] = [
        ("cos", "app.upic.cos", "1.1.3"),
        ("custom-http", "app.upic.custom-http", "1.0.5"),
        ("github", "app.upic.github", "1.0.5"),
        ("imgur", "app.upic.imgur", "1.1.4"),
        ("lsky", "app.upic.lsky", "1.0.5"),
        ("oss", "app.upic.oss", "1.1.3"),
        ("qiniu", "app.upic.qiniu", "1.1.3"),
        ("s3", "app.upic.s3", "1.2.2"),
        ("see", "app.upic.see", "1.0.5"),
        ("webdav", "app.upic.webdav", "1.0.5"),
    ]

    private var repository: URL {
        var url = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }

    @Test func allTenBundledOfficialManifestsDeclareValidHTTPSUpdateSource() async throws {
        let officialRoot = repository.appendingPathComponent("OfficialPlugins", isDirectory: true)
        let discoveredSlugs = try FileManager.default.contentsOfDirectory(
            at: officialRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).compactMap { url -> String? in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            let name = url.lastPathComponent
            guard name != "dist", name != "releases" else { return nil }
            return name
        }.sorted()
        #expect(discoveredSlugs == Self.expectedSlugs.map(\.slug))

        let bundledDirectories = Self.expectedSlugs.map { officialRoot.appendingPathComponent($0.slug, isDirectory: true) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-official-updates-meta-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        let catalog = try PluginCatalog(rootDirectory: root, bundledDirectories: bundledDirectories)
        let inventory = try await catalog.inventory()
        #expect(inventory.issues.isEmpty)
        #expect(inventory.packages.count == 10)

        for entry in Self.expectedSlugs {
            let manifestURL = officialRoot.appendingPathComponent("\(entry.slug)/manifest.json")
            let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf: manifestURL))
            try PackageValidation.manifest(manifest)

            #expect(manifest.id == entry.id)
            #expect(manifest.version == entry.version)
            let minimum = try #require(manifest.minHostVersion)
            #expect(try PluginHostCompatibility.supports(minimum))
            #expect(try PluginVersion(manifest.version) > PluginVersion("0.1.4"))
            #expect(try PluginVersion(manifest.version) > PluginVersion("0.1.5"))
            #expect(try PluginVersion(manifest.version) > PluginVersion("0.1.6"))

            let expectedUpdateURL = "\(Self.officialUpdateBaseURL)\(entry.id).json"
            #expect(manifest.updateURL == expectedUpdateURL)

            let validatedURL = try PluginNetworkPolicy.secureDownloadURL(try #require(manifest.updateURL))
            #expect(validatedURL.scheme == "https")
            #expect(validatedURL.host == "plugins.upic.svend.cc")
            #expect(validatedURL.path == "/updates/\(entry.id).json")
            #expect(validatedURL.user == nil && validatedURL.password == nil && validatedURL.fragment == nil)

            // Ensure insecure http:// scheme is rejected for the same endpoint.
            let insecureURL = expectedUpdateURL.replacingOccurrences(of: "https://", with: "http://")
            #expect(throws: PluginFailure.networkDenied) {
                _ = try PluginNetworkPolicy.securePackageURL(insecureURL)
            }

            let installed = try await catalog.package(id: entry.id)
            #expect(installed.isBundled)
            #expect(installed.manifest == manifest)
            #expect(try await catalog.isTrusted(installed))
            #expect(try await catalog.automaticUpdatesEnabled(for: entry.id))
            #expect(try await catalog.updateSource(for: entry.id) == PluginUpdateSource(
                pluginID: entry.id,
                indexURL: expectedUpdateURL
            ))
        }
    }

    @Test func officialPluginHTTPSAndSHA256UpdateVerifiesEndToEndAndRejectsTamperingDowngradeAndEscalation() async throws {
        let s3Directory = repository.appendingPathComponent("OfficialPlugins/s3", isDirectory: true)
        let baselineManifest = try JSONDecoder().decode(
            PluginManifest.self,
            from: Data(contentsOf: s3Directory.appendingPathComponent("manifest.json"))
        )
        let scriptBytes = try Data(contentsOf: s3Directory.appendingPathComponent("plugin.js"))
        let enLocaleBytes = try Data(contentsOf: s3Directory.appendingPathComponent("locales/en.json"))
        let zhLocaleBytes = try Data(contentsOf: s3Directory.appendingPathComponent("locales/zh-Hans.json"))

        let expectedUpdateURL = try #require(baselineManifest.updateURL)
        let source = PluginUpdateSource(pluginID: baselineManifest.id, indexURL: expectedUpdateURL)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-official-e2e-update-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        let catalog = try PluginCatalog(
            rootDirectory: root.appendingPathComponent("catalog", isDirectory: true),
            bundledDirectories: [s3Directory]
        )
        #expect(try await catalog.updateSource(for: baselineManifest.id) == source)

        func buildPackage(manifest: PluginManifest) throws -> Data {
            try makeStoreZip([
                ("locales/en.json", enLocaleBytes),
                ("locales/zh-Hans.json", zhLocaleBytes),
                ("manifest.json", JSONEncoder().encode(manifest)),
                ("plugin.js", scriptBytes),
            ])
        }

        func makeOffer(
            manifest: PluginManifest,
            archive: Data,
            offerID: String? = nil,
            packageURL: String? = nil,
            sha256: String? = nil
        ) -> PluginUpdateOffer {
            PluginUpdateOffer(
                id: offerID ?? manifest.id,
                version: manifest.version,
                packageURL: packageURL ?? "\(Self.githubReleaseBaseURL)\(manifest.id)-\(manifest.version).upicplugin",
                sha256: sha256 ?? PackageValidation.digest(archive),
                minHostVersion: manifest.minHostVersion
            )
        }

        let baselineParts = try PluginVersion(baselineManifest.version).parts
        let nextVersion = "\(baselineParts[0]).\(baselineParts[1]).\(baselineParts[2] + 1)"
        var upgradedManifest = baselineManifest
        upgradedManifest.version = nextVersion
        let upgradedArchive = try buildPackage(manifest: upgradedManifest)
        let validOffer = makeOffer(manifest: upgradedManifest, archive: upgradedArchive)
        func indexData(_ offer: PluginUpdateOffer) throws -> Data {
            try JSONEncoder().encode(["releases": [offer]])
        }
        let validOfferData = try indexData(validOffer)

        // 1. Versioned update index decodes and validates cleanly.
        let decodedOffer = try PluginCatalog.decodeUpdateOffer(validOfferData, expectedPluginID: source.pluginID)
        #expect(decodedOffer == validOffer)

        // 2. Wrong plugin ID, malformed SHA-256, and insecure http:// packageURL fail validation.
        let wrongIDData = try indexData(makeOffer(manifest: upgradedManifest, archive: upgradedArchive, offerID: "app.upic.oss"))
        #expect(throws: (any Error).self) {
            try PluginCatalog.decodeUpdateOffer(wrongIDData, expectedPluginID: source.pluginID)
        }
        let badDigestData = try indexData(makeOffer(manifest: upgradedManifest, archive: upgradedArchive, sha256: "not-a-sha256"))
        #expect(throws: (any Error).self) {
            try PluginCatalog.decodeUpdateOffer(badDigestData, expectedPluginID: source.pluginID)
        }
        let insecureURLData = try indexData(makeOffer(
            manifest: upgradedManifest,
            archive: upgradedArchive,
            packageURL: "http://plugins.upic.svend.cc/updates/packages/\(upgradedManifest.id)-\(nextVersion).upicplugin"
        ))
        #expect(throws: PluginFailure.networkDenied) {
            try PluginCatalog.decodeUpdateOffer(insecureURLData, expectedPluginID: source.pluginID)
        }

        // 3. Tampered archive bytes fail SHA-256 verification before install.
        var tamperedArchive = upgradedArchive
        tamperedArchive.append(0x00)
        await #expect(throws: PluginFailure.changedPackage) {
            try await catalog.installVerifiedUpdate(
                offer: validOffer,
                packageArchive: tamperedArchive,
                source: source,
                requiresAutomaticUpdates: true
            )
        }

        // 4. Changed updateURL or permission escalation is rejected for automatic installation.
        var changedURLManifest = upgradedManifest
        changedURLManifest.updateURL = "https://mirror.example.invalid/updates/app.upic.s3.json"
        let changedURLArchive = try buildPackage(manifest: changedURLManifest)
        let changedURLOffer = makeOffer(manifest: changedURLManifest, archive: changedURLArchive)
        await #expect(throws: (any Error).self) {
            try await catalog.installVerifiedUpdate(
                offer: changedURLOffer,
                packageArchive: changedURLArchive,
                source: source,
                requiresAutomaticUpdates: true
            )
        }

        var escalatedManifest = upgradedManifest
        escalatedManifest.allowedHosts.append("evil.example.invalid")
        let escalatedArchive = try buildPackage(manifest: escalatedManifest)
        let escalatedOffer = makeOffer(manifest: escalatedManifest, archive: escalatedArchive)
        await #expect(throws: (any Error).self) {
            try await catalog.installVerifiedUpdate(
                offer: escalatedOffer,
                packageArchive: escalatedArchive,
                source: source,
                requiresAutomaticUpdates: true
            )
        }

        // 5. End-to-end automatic update over HTTPS with GitHub Releases 302 redirect succeeds and runs in QuickJS.
        let indexURL = try #require(URL(string: expectedUpdateURL))
        let releaseURL = try #require(URL(string: validOffer.packageURL))
        let assetURL = try #require(URL(string: "\(Self.githubAssetBaseURL)\(upgradedManifest.id)-\(nextVersion).upicplugin"))
        OfficialUpdateStubProtocol.install { request in
            if request.url == indexURL {
                let ok = HTTPURLResponse(url: indexURL, statusCode: 200, httpVersion: "HTTP/1.1",
                                         headerFields: ["Content-Length": "\(validOfferData.count)"])!
                return .data(ok, validOfferData)
            }
            if request.url == releaseURL {
                let redirect = HTTPURLResponse(url: releaseURL, statusCode: 302, httpVersion: "HTTP/1.1",
                                               headerFields: ["Location": assetURL.absoluteString])!
                return .redirect(redirect, URLRequest(url: assetURL))
            }
            if request.url == assetURL {
                let ok = HTTPURLResponse(url: assetURL, statusCode: 200, httpVersion: "HTTP/1.1",
                                         headerFields: ["Content-Length": "\(upgradedArchive.count)"])!
                return .data(ok, upgradedArchive)
            }
            let notFound = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            return .data(notFound, Data())
        }
        defer { OfficialUpdateStubProtocol.reset() }

        let installedUpgrade = try #require(
            await catalog.installVerifiedUpdate(
                for: baselineManifest.id,
                requiresAutomaticUpdates: true,
                protocolClasses: [OfficialUpdateStubProtocol.self]
            )
        )
        #expect(installedUpgrade.manifest.version == nextVersion)
        #expect(try await catalog.isTrusted(installedUpgrade))
        #expect(try await catalog.package(id: baselineManifest.id).manifest.version == nextVersion)
        #expect(try await catalog.package(id: baselineManifest.id, version: baselineManifest.version).manifest.version == baselineManifest.version)

        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let context = PluginContext(
            config: [
                "endpoint": "https://bucket.storage.example",
                "publicBaseURL": "https://cdn.example/images",
                "region": "us-east-1",
            ],
            secrets: ["accessKey": "synthetic-access", "secretKey": "synthetic-secret"],
            file: UploadFileInfo(
                name: "verified-update.png",
                size: 3,
                mimeType: "image/png",
                sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                md5: "900150983cd24fb0d6963f7d28e17f72"
            ),
            objectKey: "folder/verified-update.png",
            now: Date(timeIntervalSince1970: 1_600_000_060)
        )
        let prepared = try await runtime.prepare(plugin: installedUpgrade, context: context)
        #expect(prepared.method == "PUT")
        let finish = try await runtime.finish(
            plugin: installedUpgrade,
            context: context,
            prepared: prepared,
            response: PluginResponse(status: 200, body: "")
        )
        #expect(finish.url == "https://cdn.example/images/folder/verified-update.png")

        // 6. Same-version replay and older downgrade version are ignored without replacing active version.
        #expect(
            try await catalog.installVerifiedUpdate(
                offer: validOffer,
                packageArchive: upgradedArchive,
                source: source,
                requiresAutomaticUpdates: true
            ) == nil
        )

        let downgradeVersion: String
        if baselineParts[2] > 0 {
            downgradeVersion = "\(baselineParts[0]).\(baselineParts[1]).\(baselineParts[2] - 1)"
        } else if baselineParts[1] > 0 {
            downgradeVersion = "\(baselineParts[0]).\(baselineParts[1] - 1).9"
        } else {
            downgradeVersion = "\(max(0, baselineParts[0] - 1)).9.9"
        }
        var downgradeManifest = baselineManifest
        downgradeManifest.version = downgradeVersion
        #expect(try PluginVersion(downgradeManifest.version) < PluginVersion(baselineManifest.version))
        let downgradeArchive = try buildPackage(manifest: downgradeManifest)
        let downgradeOffer = makeOffer(manifest: downgradeManifest, archive: downgradeArchive)
        #expect(
            try await catalog.installVerifiedUpdate(
                offer: downgradeOffer,
                packageArchive: downgradeArchive,
                source: source,
                requiresAutomaticUpdates: true
            ) == nil
        )
        #expect(try await catalog.package(id: baselineManifest.id).manifest.version == nextVersion)
    }

    @Test func officialBundledPluginAutoUpdatesConfigChangesSilentlyWhileBlockingSecurityEscalation() async throws {
        let s3Directory = repository.appendingPathComponent("OfficialPlugins/s3", isDirectory: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-official-streamlined-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        let catalog = try PluginCatalog(rootDirectory: root, bundledDirectories: [s3Directory])
        let baseline = try await catalog.package(id: "app.upic.s3")
        let source = try #require(await catalog.updateSource(for: "app.upic.s3"))

        let pluginJS = try Data(contentsOf: s3Directory.appendingPathComponent("plugin.js"))
        let enLocale = try Data(contentsOf: s3Directory.appendingPathComponent("locales/en.json"))
        let zhLocale = try Data(contentsOf: s3Directory.appendingPathComponent("locales/zh-Hans.json"))

        func buildArchive(manifest: PluginManifest) throws -> (PluginUpdateOffer, Data) {
            let manifestData = try JSONEncoder().encode(manifest)
            let archive = makeStoreZip([
                ("locales/en.json", enLocale),
                ("locales/zh-Hans.json", zhLocale),
                ("manifest.json", manifestData),
                ("plugin.js", pluginJS),
            ])
            let offer = PluginUpdateOffer(
                id: manifest.id,
                version: manifest.version,
                packageURL: "\(Self.githubReleaseBaseURL)\(manifest.id)-\(manifest.version).upicplugin",
                sha256: PackageValidation.digest(archive),
                minHostVersion: manifest.minHostVersion
            )
            return (offer, archive)
        }

        let parts = try PluginVersion(baseline.manifest.version).parts
        func patch(_ increment: Int) -> String {
            "\(parts[0]).\(parts[1]).\(parts[2] + increment)"
        }

        // 1. Official bundled plugin adding a new non-secret field activates silently.
        var featureManifest = baseline.manifest
        featureManifest.version = patch(1)
        featureManifest.fields.append(
            PluginField(
                id: "storageClass",
                label: "Storage Class",
                type: .choice,
                required: false,
                options: [PluginField.Option(value: "STANDARD", label: "Standard")]
            )
        )
        let (featureOffer, featureArchive) = try buildArchive(manifest: featureManifest)
        let autoOutcome = try await catalog.applyAutomaticUpdate(
            offer: featureOffer,
            packageArchive: featureArchive,
            source: source
        )
        if case .installed(let installed) = autoOutcome {
            #expect(installed.manifest.version == featureManifest.version)
            #expect(try await catalog.isTrusted(installed))
        } else {
            Issue.record("Expected official feature update to install silently, got \(autoOutcome)")
        }

        // 2. When automatic updates are OFF, manual update activates a safe official update immediately.
        try await catalog.setAutomaticUpdates(for: "app.upic.s3", enabled: false)
        var manualManifest = featureManifest
        manualManifest.version = patch(2)
        let (manualOffer, manualArchive) = try buildArchive(manifest: manualManifest)
        let offOutcome = try await catalog.applyAutomaticUpdate(
            offer: manualOffer,
            packageArchive: manualArchive,
            source: source
        )
        #expect(offOutcome == .available(manualOffer))

        var futureOffer = manualOffer
        futureOffer.version = patch(10)
        futureOffer.packageURL = "https://plugins.upic.svend.cc/updates/packages/future.upicplugin"
        futureOffer.minHostVersion = "999.0.0"
        let offerData = try JSONEncoder().encode(["releases": [futureOffer, manualOffer]])
        let indexURL = try #require(URL(string: source.indexURL))
        let packageURL = try #require(URL(string: manualOffer.packageURL))
        OfficialUpdateStubProtocol.install { request in
            if request.url == indexURL {
                let ok = HTTPURLResponse(url: indexURL, statusCode: 200, httpVersion: "HTTP/1.1",
                                         headerFields: ["Content-Length": "\(offerData.count)"])!
                return .data(ok, offerData)
            }
            if request.url == packageURL {
                let ok = HTTPURLResponse(url: packageURL, statusCode: 200, httpVersion: "HTTP/1.1",
                                         headerFields: ["Content-Length": "\(manualArchive.count)"])!
                return .data(ok, manualArchive)
            }
            let notFound = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            return .data(notFound, Data())
        }
        defer { OfficialUpdateStubProtocol.reset() }

        let manualOutcome = try await catalog.applyManualVerifiedUpdate(
            for: "app.upic.s3",
            protocolClasses: [OfficialUpdateStubProtocol.self]
        )
        if case .installed(let installed) = manualOutcome {
            #expect(installed.manifest.version == manualManifest.version)
            #expect(try await catalog.isTrusted(installed))
        } else {
            Issue.record("Expected manual update on official plugin to install immediately, got \(manualOutcome)")
        }

        // 3. Adding a new secret credential field or allowedHost still stages for approval.
        try await catalog.setAutomaticUpdates(for: "app.upic.s3", enabled: true)
        var secretManifest = manualManifest
        secretManifest.version = patch(3)
        secretManifest.fields.append(PluginField(id: "extraSecret", label: "Extra Secret", type: .secret, required: false))
        let (secretOffer, secretArchive) = try buildArchive(manifest: secretManifest)
        let secretOutcome = try await catalog.applyAutomaticUpdate(
            offer: secretOffer,
            packageArchive: secretArchive,
            source: source
        )
        if case .approvalRequired(let staged) = secretOutcome {
            #expect(staged.manifest.version == secretManifest.version)
            #expect(try await !catalog.isTrusted(staged))
            try await catalog.removeUntrustedOrStaged(id: staged.manifest.id, version: staged.manifest.version)
            let overview = try await catalog.overview()
            #expect(overview.pending.isEmpty)
            #expect(try await catalog.package(id: secretManifest.id).manifest.version == manualManifest.version)
            #expect(try await catalog.updateSource(for: secretManifest.id) == source)
            #expect(try await catalog.applyAutomaticUpdate(offer: secretOffer, packageArchive: secretArchive, source: source) == .upToDate)
            #expect(try await catalog.overview().pending.isEmpty)
        } else {
            Issue.record("Expected secret field addition to require approval, got \(secretOutcome)")
        }
    }
}

private final class OfficialUpdateStubProtocol: URLProtocol, @unchecked Sendable {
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
        case let .redirect(response, nextRequest):
            client?.urlProtocol(self, wasRedirectedTo: nextRequest, redirectResponse: response)
        }
    }

    override func stopLoading() {}
}

func makeStoreZip(_ entries: [(name: String, data: Data)]) -> Data {
    func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
        }
        return crc ^ 0xffffffff
    }
    func le(_ value: UInt32, bytes: Int) -> Data {
        Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }
    var body = Data()
    var central = Data()
    for (name, data) in entries.sorted(by: { $0.name < $1.name }) {
        let nameData = Data(name.utf8)
        let offset = body.count
        let crc = crc32(data)
        body += le(0x04034b50, bytes: 4)
        for v: UInt32 in [20, 0x0800, 0, 0, 33] { body += le(v, bytes: 2) }
        for v in [crc, UInt32(data.count), UInt32(data.count)] { body += le(v, bytes: 4) }
        body += le(UInt32(nameData.count), bytes: 2)
        body += le(0, bytes: 2)
        body += nameData
        body += data

        central += le(0x02014b50, bytes: 4)
        for v: UInt32 in [20, 20, 0x0800, 0, 0, 33] { central += le(v, bytes: 2) }
        for v in [crc, UInt32(data.count), UInt32(data.count)] { central += le(v, bytes: 4) }
        for v in [UInt32(nameData.count), 0, 0, 0, 0] { central += le(v, bytes: 2) }
        central += le(0, bytes: 4)
        central += le(UInt32(offset), bytes: 4)
        central += nameData
    }
    var end = le(0x06054b50, bytes: 4)
    for v in [UInt32(0), 0, UInt32(entries.count), UInt32(entries.count)] { end += le(v, bytes: 2) }
    end += le(UInt32(central.count), bytes: 4)
    end += le(UInt32(body.count), bytes: 4)
    end += le(0, bytes: 2)
    return body + central + end
}
