import CryptoKit
import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

@Suite struct OfficialPluginSignedUpdateTests {
    private static let officialUpdateBaseURL = "https://plugins.upic.svend.cc/updates/"
    private static let officialPackageBaseURL = "https://plugins.upic.svend.cc/updates/packages/"
    private static let officialPublicKey = "l9IMzf9dc2yGEBlmqrBJMaFC0YEqltAVWfHkTcRlWp4="
    private static let expectedSlugs: [(slug: String, id: String, version: String)] = [
        ("cos", "app.upic.cos", "1.0.0"),
        ("custom-http", "app.upic.custom-http", "1.0.0"),
        ("github", "app.upic.github", "1.0.0"),
        ("imgur", "app.upic.imgur", "1.0.0"),
        ("lsky", "app.upic.lsky", "1.0.0"),
        ("oss", "app.upic.oss", "1.0.0"),
        ("qiniu", "app.upic.qiniu", "1.0.0"),
        ("s3", "app.upic.s3", "1.0.0"),
        ("see", "app.upic.see", "1.0.0"),
        ("webdav", "app.upic.webdav", "1.0.0"),
    ]

    private var repository: URL {
        var url = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }

    @Test func allTenBundledOfficialManifestsDeclareValidSignedUpdateSource() async throws {
        let rawKeyData = try #require(Data(base64Encoded: Self.officialPublicKey))
        #expect(rawKeyData.count == 32)
        #expect(rawKeyData.base64EncodedString() == Self.officialPublicKey)
        _ = try Curve25519.Signing.PublicKey(rawRepresentation: rawKeyData)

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
            #expect(try PluginVersion(manifest.version) > PluginVersion("0.1.4"))
            #expect(try PluginVersion(manifest.version) > PluginVersion("0.1.5"))
            #expect(try PluginVersion(manifest.version) > PluginVersion("0.1.6"))

            let expectedUpdateURL = "\(Self.officialUpdateBaseURL)\(entry.id).json"
            #expect(manifest.updateURL == expectedUpdateURL)
            #expect(manifest.updatePublicKey == Self.officialPublicKey)

            let validatedURL = try PluginNetworkPolicy.securePackageURL(try #require(manifest.updateURL))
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
                indexURL: expectedUpdateURL,
                publicKeyBase64: Self.officialPublicKey
            ))
        }
    }

    @Test func officialPluginSignedOfferVerifiesEndToEndAndRejectsTamperingWrongKeyAndDowngrade() async throws {
        let s3Directory = repository.appendingPathComponent("OfficialPlugins/s3", isDirectory: true)
        let originalManifest = try JSONDecoder().decode(
            PluginManifest.self,
            from: Data(contentsOf: s3Directory.appendingPathComponent("manifest.json"))
        )
        let scriptBytes = try Data(contentsOf: s3Directory.appendingPathComponent("plugin.js"))
        let enLocaleBytes = try Data(contentsOf: s3Directory.appendingPathComponent("locales/en.json"))
        let zhLocaleBytes = try Data(contentsOf: s3Directory.appendingPathComponent("locales/zh-Hans.json"))

        let ephemeralPrivateKey = Curve25519.Signing.PrivateKey()
        let ephemeralPublicKey = ephemeralPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let expectedUpdateURL = try #require(originalManifest.updateURL)
        let source = PluginUpdateSource(
            pluginID: originalManifest.id,
            indexURL: expectedUpdateURL,
            publicKeyBase64: ephemeralPublicKey
        )

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-official-e2e-update-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        // Install a bundled copy of the official S3 plugin bound to the ephemeral Ed25519 key.
        var baselineManifest = originalManifest
        baselineManifest.updatePublicKey = ephemeralPublicKey
        let bundledSourceDir = root.appendingPathComponent("bundled-s3", isDirectory: true)
        try FileManager.default.createDirectory(
            at: bundledSourceDir.appendingPathComponent("locales", isDirectory: true),
            withIntermediateDirectories: true
        )
        try JSONEncoder().encode(baselineManifest).write(to: bundledSourceDir.appendingPathComponent("manifest.json"))
        try scriptBytes.write(to: bundledSourceDir.appendingPathComponent("plugin.js"))
        try enLocaleBytes.write(to: bundledSourceDir.appendingPathComponent("locales/en.json"))
        try zhLocaleBytes.write(to: bundledSourceDir.appendingPathComponent("locales/zh-Hans.json"))

        let catalog = try PluginCatalog(
            rootDirectory: root.appendingPathComponent("catalog", isDirectory: true),
            bundledDirectories: [bundledSourceDir]
        )
        #expect(try await catalog.updateSource(for: originalManifest.id) == source)

        func buildPackage(manifest: PluginManifest) throws -> Data {
            try makeStoreZip([
                ("locales/en.json", enLocaleBytes),
                ("locales/zh-Hans.json", zhLocaleBytes),
                ("manifest.json", JSONEncoder().encode(manifest)),
                ("plugin.js", scriptBytes),
            ])
        }

        func signOffer(
            manifest: PluginManifest,
            archive: Data,
            offerID: String? = nil,
            packageURL: String? = nil,
            signingKey: Curve25519.Signing.PrivateKey = ephemeralPrivateKey
        ) throws -> (offer: PluginUpdateOffer, envelopeData: Data) {
            let offer = PluginUpdateOffer(
                id: offerID ?? manifest.id,
                version: manifest.version,
                packageURL: packageURL ?? "\(Self.officialPackageBaseURL)\(manifest.id)-\(manifest.version).upicplugin",
                sha256: PackageValidation.digest(archive)
            )
            let payload = try JSONEncoder().encode(offer)
            let signature = try signingKey.signature(for: payload)
            let envelope = SignedPluginUpdate(payload: payload, signature: signature)
            return (offer, try JSONEncoder().encode(envelope))
        }

        // Next patch version signed by the ephemeral Ed25519 key.
        let baselineParts = try PluginVersion(baselineManifest.version).parts
        let nextVersion = "\(baselineParts[0]).\(baselineParts[1]).\(baselineParts[2] + 1)"
        var upgradedManifest = baselineManifest
        upgradedManifest.version = nextVersion
        let upgradedArchive = try buildPackage(manifest: upgradedManifest)
        let (expectedOffer, validEnvelopeData) = try signOffer(manifest: upgradedManifest, archive: upgradedArchive)

        // 1. Valid signed offer verifies cleanly against the trusted source.
        let verifiedOffer = try PluginCatalog.verifySignedOffer(validEnvelopeData, source: source)
        #expect(verifiedOffer == expectedOffer)

        // 2. Wrong signing key (different ephemeral key) and wrong trusted public key (real official key) fail.
        let wrongKeyEnvelope = try signOffer(
            manifest: upgradedManifest,
            archive: upgradedArchive,
            signingKey: Curve25519.Signing.PrivateKey()
        ).envelopeData
        #expect(throws: PluginFailure.changedPackage) {
            try PluginCatalog.verifySignedOffer(wrongKeyEnvelope, source: source)
        }
        let officialKeySource = PluginUpdateSource(
            pluginID: originalManifest.id,
            indexURL: expectedUpdateURL,
            publicKeyBase64: Self.officialPublicKey
        )
        #expect(throws: PluginFailure.changedPackage) {
            try PluginCatalog.verifySignedOffer(validEnvelopeData, source: officialKeySource)
        }

        // 3. Tampered payload or tampered signature fails verification.
        var tamperedPayload = try JSONDecoder().decode(SignedPluginUpdate.self, from: validEnvelopeData)
        tamperedPayload.payload.append(0x20)
        let tamperedPayloadData = try JSONEncoder().encode(tamperedPayload)
        #expect(throws: PluginFailure.changedPackage) {
            try PluginCatalog.verifySignedOffer(tamperedPayloadData, source: source)
        }
        var tamperedSignature = try JSONDecoder().decode(SignedPluginUpdate.self, from: validEnvelopeData)
        tamperedSignature.signature[0] ^= 0xff
        let tamperedSignatureData = try JSONEncoder().encode(tamperedSignature)
        #expect(throws: PluginFailure.changedPackage) {
            try PluginCatalog.verifySignedOffer(tamperedSignatureData, source: source)
        }

        // 4. Wrong plugin ID or insecure http:// packageURL fails verification.
        let wrongIDEnvelope = try signOffer(
            manifest: upgradedManifest,
            archive: upgradedArchive,
            offerID: "app.upic.oss"
        ).envelopeData
        #expect(throws: (any Error).self) {
            try PluginCatalog.verifySignedOffer(wrongIDEnvelope, source: source)
        }
        let insecurePackageEnvelope = try signOffer(
            manifest: upgradedManifest,
            archive: upgradedArchive,
            packageURL: "http://plugins.upic.svend.cc/updates/packages/\(upgradedManifest.id)-\(nextVersion).upicplugin"
        ).envelopeData
        #expect(throws: PluginFailure.networkDenied) {
            try PluginCatalog.verifySignedOffer(insecurePackageEnvelope, source: source)
        }

        // 5. Tampered archive bytes fail SHA-256 verification before install.
        var tamperedArchive = upgradedArchive
        tamperedArchive.append(0x00)
        await #expect(throws: PluginFailure.changedPackage) {
            try await catalog.installVerifiedUpdate(
                envelope: validEnvelopeData,
                packageArchive: tamperedArchive,
                source: source,
                requiresAutomaticUpdates: true
            )
        }

        // 6. Valid signed upgrade installs, becomes active & trusted, and runs in QuickJS.
        let installedUpgrade = try #require(
            await catalog.installVerifiedUpdate(
                envelope: validEnvelopeData,
                packageArchive: upgradedArchive,
                source: source,
                requiresAutomaticUpdates: true
            )
        )
        #expect(installedUpgrade.manifest.version == nextVersion)
        #expect(try await catalog.isTrusted(installedUpgrade))
        #expect(try await catalog.package(id: originalManifest.id).manifest.version == nextVersion)
        #expect(try await catalog.package(id: originalManifest.id, version: baselineManifest.version).manifest.version == baselineManifest.version)

        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let context = PluginContext(
            config: [
                "endpoint": "https://bucket.storage.example",
                "publicBaseURL": "https://cdn.example/images",
                "region": "us-east-1",
            ],
            secrets: ["accessKey": "synthetic-access", "secretKey": "synthetic-secret"],
            file: UploadFileInfo(
                name: "signed-update.png",
                size: 3,
                mimeType: "image/png",
                sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                md5: "900150983cd24fb0d6963f7d28e17f72"
            ),
            objectKey: "folder/signed-update.png",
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
        #expect(finish.url == "https://cdn.example/images/folder/signed-update.png")

        // 7. Same-version replay and older downgrade version are rejected even with valid signatures.
        #expect(
            try await catalog.installVerifiedUpdate(
                envelope: validEnvelopeData,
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
        let downgradeEnvelope = try signOffer(manifest: downgradeManifest, archive: downgradeArchive).envelopeData
        // Offer signature itself is cryptographically valid, but catalog rejects downgrade install.
        #expect(try PluginCatalog.verifySignedOffer(downgradeEnvelope, source: source).version == downgradeManifest.version)
        #expect(
            try await catalog.installVerifiedUpdate(
                envelope: downgradeEnvelope,
                packageArchive: downgradeArchive,
                source: source,
                requiresAutomaticUpdates: true
            ) == nil
        )
        #expect(try await catalog.package(id: originalManifest.id).manifest.version == nextVersion)
    }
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
