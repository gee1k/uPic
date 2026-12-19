import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

@Test(arguments: ["s3", "oss", "cos", "qiniu", "see", "imgur"])
func officialPackagesExecuteInRealQuickJS(name: String) async throws {
    let repository = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let manifestURL = repository.appendingPathComponent("OfficialPlugins/\(name)/manifest.json")
    let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf: manifestURL))
    let archive = repository.appendingPathComponent("OfficialPlugins/dist/\(manifest.id)-\(manifest.version).upicplugin")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-official-test-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let catalog = try PluginCatalog(rootDirectory: root)
    let plugin = try await catalog.install(from: archive, trust: true)
    let runtime = QuickJSPluginRuntime(catalog: catalog)
    let context = PluginContext(config: ["endpoint": "https://bucket.storage.example", "publicBaseURL": "https://cdn.example/images", "region": "us-east-1", "bucket": "examplebucket"],
                                secrets: ["accessKey": "test-access", "secretKey": "test-secret", "apiKey": "test-see", "clientID": "test-client"],
                                file: UploadFileInfo(name: "照片 +%.png", size: 3, mimeType: "image/png",
                                                     sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                                                     md5: "900150983cd24fb0d6963f7d28e17f72"),
                                objectKey: "folder/照片 +%.png", now: Date(timeIntervalSince1970: 1_600_000_060))
    let prepared = try await runtime.prepare(plugin: plugin, context: context)
    #expect(prepared.method == "PUT" || prepared.method == "POST")
    let response: PluginResponse
    switch name {
    case "see": response = PluginResponse(status: 200, body: #"{"code":200,"success":true,"message":"success","data":{"url":"https://i.see.you/cat.png","hash":"filehash","file_id":42}}"#)
    case "imgur": response = PluginResponse(status: 200, body: #"{"success":true,"data":{"link":"https://i.imgur.com/cat.png","id":"cat"}}"#)
    case "qiniu": response = PluginResponse(status: 200, body: #"{"key":"folder/照片 +%.png","hash":"etag"}"#)
    default: response = PluginResponse(status: 200, body: "")
    }
    let result = try await runtime.finish(plugin: plugin, context: context, prepared: prepared, response: response)
    #expect(result.url.hasPrefix("https://"))
    #expect(!result.url.contains("test-secret"))
}

@Test(arguments: ["s3", "oss", "cos", "qiniu", "see", "imgur"])
func officialUpgradeRetainsPinned014WhileSelectingCurrent(name: String) async throws {
    var repository = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { repository.deleteLastPathComponent() }
    let source = repository.appendingPathComponent("OfficialPlugins/\(name)")
    let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf: source.appendingPathComponent("manifest.json")))
    let currentVersion = manifest.version
    #expect(try PluginVersion(currentVersion) > PluginVersion("0.1.4"))
    let archive = repository.appendingPathComponent("OfficialPlugins/releases/0.1.4/\(manifest.id)-0.1.4.upicplugin")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-official-upgrade-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let before = try PluginCatalog(rootDirectory: root)
    let pinned = try await before.install(from: archive, trust: true)
    let pinnedBytes = try Data(contentsOf: pinned.directory.appendingPathComponent("plugin.js"))
    let after = try PluginCatalog(rootDirectory: root, bundledDirectories: [source])
    #expect(try await after.inventory().issues.isEmpty)
    let current = try await after.package(id: manifest.id)
    #expect(current.manifest.version == currentVersion)
    #expect(try await after.package(id: manifest.id, version: "0.1.4").manifest == pinned.manifest)
    #expect(try Data(contentsOf: pinned.directory.appendingPathComponent("plugin.js")) == pinnedBytes)
    let runtime = QuickJSPluginRuntime(catalog: after)
    let context = PluginContext(config: ["endpoint": "https://bucket.storage.example", "publicBaseURL": "https://cdn.example/images", "region": "us-east-1", "bucket": "examplebucket"],
        secrets: ["accessKey": "test-access", "secretKey": "test-secret", "apiKey": "test-see", "clientID": "test-client"],
        file: UploadFileInfo(name: "a.png", size: 3, mimeType: "image/png", sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", md5: "900150983cd24fb0d6963f7d28e17f72"),
        objectKey: "folder/a.png", now: Date(timeIntervalSince1970: 1_600_000_060))
    for package in [pinned, current] {
        let prepared = try await runtime.prepare(plugin: package, context: context)
        let response: PluginResponse
        switch name {
        case "see":
            let code = package.manifest.version == "0.1.4" ? 0 : 200
            response = PluginResponse(status: 200, body: #"{"code":\#(code),"data":{"url":"https://i.see.you/a.png","hash":"filehash","file_id":42}}"#)
        case "imgur": response = PluginResponse(status: 200, body: #"{"success":true,"data":{"link":"https://i.imgur.com/a.png","id":"asset"}}"#)
        case "qiniu": response = PluginResponse(status: 200, body: #"{"key":"folder/a.png","hash":"etag"}"#)
        default: response = PluginResponse(status: 200, body: "")
        }
        let result = try await runtime.finish(plugin: package, context: context, prepared: prepared, response: response)
        #expect(result.url.hasPrefix("https://"))
    }
}

@Test func s3ChecksumUpgradePreservesQueuedPreChecksumPackageAndRequestContract() async throws {
    var repository = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { repository.deleteLastPathComponent() }
    let archive = repository.appendingPathComponent("OfficialPlugins/releases/0.1.4/app.upic.s3-0.1.4.upicplugin")
    let archiveBytes = try Data(contentsOf: archive)
    let source = repository.appendingPathComponent("OfficialPlugins/s3")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-s3-checksum-upgrade-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let before = try PluginCatalog(rootDirectory: root)
    let old = try await before.install(from: archive, trust: true)
    let oldScript = try Data(contentsOf: old.directory.appendingPathComponent("plugin.js"))
    let queued = UploadJob(destination: Destination(name: "Synthetic S3", pluginID: "app.upic.s3"),
        pluginVersion: old.manifest.version, filename: "a.png", stagedFileName: "a.png", objectKey: "folder/a.png")
    let restored = try JSONDecoder().decode(UploadJob.self, from: JSONEncoder().encode(queued))
    let after = try PluginCatalog(rootDirectory: root, bundledDirectories: [source])
    let pinned = try await after.package(id: restored.destination.pluginID, version: restored.pluginVersion)
    let current = try await after.package(id: restored.destination.pluginID)
    let expectedS3Version = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf: source.appendingPathComponent("manifest.json"))).version
    #expect(pinned.manifest.version == "0.1.4")
    #expect(current.manifest.version == expectedS3Version)
    #expect(try PluginVersion(current.manifest.version) > PluginVersion("0.1.4"))
    #expect(try Data(contentsOf: pinned.directory.appendingPathComponent("plugin.js")) == oldScript)
    #expect(try Data(contentsOf: archive) == archiveBytes)
    let runtime = QuickJSPluginRuntime(catalog: after)
    let context = PluginContext(config: ["endpoint": "https://bucket.storage.example", "publicBaseURL": "https://cdn.example", "region": "us-east-1"],
        secrets: ["accessKey": "test-access", "secretKey": "test-secret"],
        file: UploadFileInfo(name: restored.filename, size: 3, mimeType: "image/png",
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            md5: "900150983cd24fb0d6963f7d28e17f72"), objectKey: restored.objectKey,
        now: Date(timeIntervalSince1970: 1_600_000_060))
    let oldRequest = try await runtime.prepare(plugin: pinned, context: context)
    let newRequest = try await runtime.prepare(plugin: current, context: context)
    #expect(oldRequest.headers["content-md5"] == nil)
    #expect(newRequest.headers["content-md5"] == "kAFQmDzST7DWlj99KOF/cg==")
    #expect(newRequest.headers["authorization"]?.contains("SignedHeaders=content-md5;") == true)
    #expect(newRequest.url == oldRequest.url)
    for (package, request) in [(pinned, oldRequest), (current, newRequest)] {
        let result = try await runtime.finish(plugin: package, context: context, prepared: request,
            response: PluginResponse(status: 200, body: ""))
        #expect(result.url == "https://cdn.example/folder/a.png")
    }
}

@Test func s3SupportsOptionalACLOverrideAndHTTPPublicURLInQuickJS() async throws {
    var repository = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { repository.deleteLastPathComponent() }
    let source = repository.appendingPathComponent("OfficialPlugins/s3")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-s3-acl-http-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let catalog = try PluginCatalog(rootDirectory: root, bundledDirectories: [source])
    let plugin = try await catalog.package(id: "app.upic.s3")
    let runtime = QuickJSPluginRuntime(catalog: catalog)
    let file = UploadFileInfo(
        name: "a.png", size: 3, mimeType: "image/png",
        sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        md5: "900150983cd24fb0d6963f7d28e17f72"
    )
    let overrideContext = PluginContext(
        config: [
            "endpoint": "https://bucket.storage.example",
            "publicBaseURL": "http://cdn.example:8080/images",
            "region": "us-east-1",
            "acl": "public-read"
        ],
        secrets: ["accessKey": "test-access", "secretKey": "test-secret"],
        file: file,
        objectKey: "folder/a.png",
        now: Date(timeIntervalSince1970: 1_600_000_060)
    )
    let prepared = try await runtime.prepare(plugin: plugin, context: overrideContext)
    #expect(prepared.headers["x-amz-acl"] == "public-read")
    #expect(prepared.headers["authorization"]?.contains("x-amz-acl;") == true)
    #expect(prepared.resultURL == "http://cdn.example:8080/images/folder/a.png")
    let finished = try await runtime.finish(
        plugin: plugin,
        context: overrideContext,
        prepared: prepared,
        response: PluginResponse(status: 200, body: "")
    )
    #expect(finished.url == "http://cdn.example:8080/images/folder/a.png")

    let defaultContext = PluginContext(
        config: [
            "endpoint": "https://bucket.storage.example",
            "publicBaseURL": "http://cdn.example/images",
            "region": "us-east-1",
            "acl": "default"
        ],
        secrets: ["accessKey": "test-access", "secretKey": "test-secret"],
        file: file,
        objectKey: "folder/a.png",
        now: Date(timeIntervalSince1970: 1_600_000_060)
    )
    let defaultPrepared = try await runtime.prepare(plugin: plugin, context: defaultContext)
    #expect(defaultPrepared.headers["x-amz-acl"] == nil)
}

@Test func regionalDeleteAndIPv6RequestsPassNativeNetworkChecks() async throws {
    var repository = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
    for _ in 0..<5 { repository.deleteLastPathComponent() }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-addresses-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let catalog = try PluginCatalog(rootDirectory: root, bundledDirectories: ["s3", "qiniu", "custom-http"].map {
        repository.appendingPathComponent("OfficialPlugins/\($0)")
    })
    let runtime = QuickJSPluginRuntime(catalog: catalog)
    let credentials = ["accessKey": " access ", "secretKey": " secret "]
    let file = UploadFileInfo(name: "image.png", size: 1, mimeType: "image/png",
                              sha256: String(repeating: "a", count: 64), md5: String(repeating: "b", count: 32))
    let s3 = try await catalog.package(id: "app.upic.s3")
    let storage = ["endpoint": "http://[::1]:9000/bucket", "publicBaseURL": "http://[::1]:9001/photos"]
    let upload = PluginContext(config: storage, secrets: credentials, file: file, objectKey: file.name)
    let signed = try await runtime.prepare(plugin: s3, context: upload)
    #expect(signed.url == "http://[::1]:9000/bucket/image.png")
    #expect(signed.resultURL == "http://[::1]:9001/photos/image.png")
    try PluginNetworkPolicy.validate(signed, plugin: s3, configuration: storage)

    let custom = try await catalog.package(id: "app.upic.custom-http")
    let config = ["endpoint": "http://[::1]:9000/upload?type=file", "responseURLTemplate": "$[0].src"]
    let context = PluginContext(config: config, secrets: [:], file: file, objectKey: file.name)
    let request = try await runtime.prepare(plugin: custom, context: context)
    try PluginNetworkPolicy.validate(request, plugin: custom, configuration: config)
    let response = PluginResponse(status: 200, body: #"[{"src":"http://[::1]:9000/image.png"}]"#)
    let result = try await runtime.finish(plugin: custom, context: context, prepared: request, response: response)
    #expect(result.url == "http://[::1]:9000/image.png")

    let qiniu = try await catalog.package(id: "app.upic.qiniu")
    let regional = ["endpoint": "https://upload-z2.qiniup.com", "bucket": "photos"]
    let record = DeleteRecordInfo(remoteKey: file.name, remoteID: file.name, url: result.url, filename: file.name)
    let deletion = DeleteContext(config: regional, secrets: credentials, record: record, now: .now)
    let plan = try await runtime.prepareDelete(plugin: qiniu, context: deletion)
    #expect(plan.url.hasPrefix("https://rs-z2.qiniuapi.com/delete/"))
    #expect(plan.headers["Host"] == "rs-z2.qiniuapi.com")
    try PluginNetworkPolicy.validate(plan, plugin: qiniu, configuration: regional)
}
