import Foundation
import Testing
import UPicDomain

struct FileSaveRuleTests {
    private let id = UUID(uuidString: "01234567-89AB-4CDE-8FAB-0123456789AB")!
    private let date = Date(timeIntervalSince1970: 1_735_689_599) // 2024-12-31 23:59:59 UTC
    private let utc = TimeZone(secondsFromGMT: 0)!

    @Test func explicitGregorianTimeZoneTokensAndLiteralBytes() throws {
        let options = FileSaveOptions(directoryMode: .custom, nameMode: .custom,
            directoryTemplate: "博客 空格/{year}/{month}/{day}", nameTemplate: "{filename}-{hour}{minute}{second}-{random}-{uuid}")
        let location = try options.resolve(filename: "100% café.tar.gz", date: date, identifier: id, timeZone: TimeZone(secondsFromGMT: 8 * 3600)!)
        let uuid = id.uuidString.lowercased()
        #expect(location.filename == "100% café.tar-075959-\(uuid)-\(uuid).gz")
        #expect(location.objectKey == "博客 空格/2025/01/01/" + location.filename)
        #expect(!location.objectKey.contains("%25"))
        let utcLocation = try options.resolve(filename: "照片.jpg", date: date, identifier: id, timeZone: utc)
        #expect(utcLocation.objectKey.hasPrefix("博客 空格/2024/12/31/照片-235959-"))
    }

    @Test func modesUseStableUUIDAndOnlyActualExtension() throws {
        for (mode, expected) in [(FileSaveOptions.NameMode.random, id.uuidString.lowercased()),
                                 (.originalWithRandom, "照片-" + id.uuidString.lowercased()), (.original, "照片")] {
            let options = FileSaveOptions(directoryMode: .root, nameMode: mode)
            #expect(try options.resolve(filename: "照片.jpg", date: date, identifier: id, timeZone: utc).objectKey == expected + ".jpg")
            #expect(try options.resolve(filename: "照片", date: date, identifier: id, timeZone: utc).objectKey == expected)
        }
        let defaults = try FileSaveOptions().resolve(filename: "photo.jpg", date: date, identifier: id, timeZone: utc)
        #expect(defaults.objectKey == "2024/12/31/" + id.uuidString.lowercased() + ".jpg")
    }

    @Test(arguments: ["{unknown}", "{year", "year}", "{{year}}", "{}"])
    func invalidTemplateGrammarIsRejected(template: String) throws {
        let options = FileSaveOptions(directoryMode: .custom, directoryTemplate: template)
        #expect(throws: FileSaveRuleError.self) { try options.validate(capability: .objectKey) }
    }

    @Test(arguments: ["/absolute", "../escape", "safe/../escape", "./relative", "safe//empty", "safe/", "C:/absolute", "safe\\escape", "line\nfeed", ""])
    func unsafeDirectorySegmentsAreRejected(template: String) throws {
        let options = FileSaveOptions(directoryMode: .custom, directoryTemplate: template)
        #expect(throws: FileSaveRuleError.self) { try options.validate(capability: .objectKey) }
    }

    @Test(arguments: ["../name", "two/names", "two\\names", "\u{0}", " ", ".", "..", ""])
    func unsafeNamesAreRejected(template: String) throws {
        let options = FileSaveOptions(nameMode: .custom, nameTemplate: template)
        #expect(throws: FileSaveRuleError.self) { try options.validate(capability: .objectKey) }
    }

    @Test func capabilitiesIgnoreOnlyUnsupportedPartsAndDoNotMutateSavedRules() throws {
        let options = FileSaveOptions(directoryMode: .custom, nameMode: .original, directoryTemplate: "../invalid")
        try options.validate(capability: .filename)
        #expect(options.directoryMode == .custom)
        #expect(throws: FileSaveRuleError.self) { try options.validate(capability: .objectKey) }
        try FileSaveOptions(directoryMode: .custom, nameMode: .custom, directoryTemplate: "{bad}", nameTemplate: "{bad}").validate(capability: .serverAssigned)
    }

    @Test func UTF8LimitsAndOnePassTokensDoNotNormalizeOrReparseInput() throws {
        let exact = String(repeating: "中", count: 83) + "ab" // 251 bytes + .jpg = 255
        let options = FileSaveOptions(directoryMode: .root, nameMode: .original)
        #expect(try options.resolve(filename: exact + ".jpg", date: date, identifier: id, timeZone: utc).filename.utf8.count == 255)
        #expect(throws: FileSaveRuleError.self) { try options.resolve(filename: exact + "x.jpg", date: date, identifier: id, timeZone: utc) }
        let decomposed = "cafe\u{301} {random} 100%.png"
        let tokenOptions = FileSaveOptions(directoryMode: .root, nameMode: .custom, nameTemplate: "{filename}")
        #expect(try tokenOptions.resolve(filename: decomposed, date: date, identifier: id, timeZone: utc).filename.utf8.elementsEqual(decomposed.utf8))
        let segment = String(repeating: "a", count: 250)
        #expect(throws: FileSaveRuleError.self) {
            try FileSaveOptions(directoryMode: .custom, directoryTemplate: Array(repeating: segment, count: 4).joined(separator: "/"))
                .resolve(filename: "photo.jpg", date: date, identifier: id, timeZone: utc)
        }
        let a = FileSaveOptions(nameTemplate: "café"), b = FileSaveOptions(nameTemplate: "cafe\u{301}")
        #expect(a != b)
    }

    @Test func oldDestinationAndJobJSONPreserveAllExistingFieldsWithoutNewKeys() throws {
        let destination = Destination(name: "旧目标", pluginID: "synthetic", configuration: ["token": "synthetic-secret\r\n", "prefix": "历史/"],
                                      imageOptions: .init(maximumDimension: 800, removeLocation: true), configuredPluginVersion: "0.1.5")
        let job = UploadJob(destination: destination, pluginVersion: "0.1.5", filename: "old.jpeg", stagedFileName: "staged.jpeg", objectKey: "old/fixed.jpeg")
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        var oldDestination = try #require(object["destination"] as? [String: Any])
        oldDestination.removeValue(forKey: "fileSaveOptions"); object["destination"] = oldDestination
        object.removeValue(forKey: "uploadFilename")
        let old = try JSONDecoder().decode(UploadJob.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.destination == destination)
        #expect(old.destination.configuration == destination.configuration)
        #expect(old.destination.fileSaveOptions == .init())
        #expect(old.uploadFilename == nil)
        #expect(old.effectiveUploadFilename == "old.jpeg")
        #expect(old.objectKey == "old/fixed.jpeg")
        #expect(old.originalByteCount == nil)
        #expect(old.uploadedByteCount == nil)
    }

    @Test func shortIDTimestampAndMD5TokensResolveDeterministicallyAndValidate() throws {
        let options = FileSaveOptions(directoryMode: .custom, nameMode: .custom,
            directoryTemplate: "{timestamp}/{shortid}", nameTemplate: "{filename}-{shortid}-{timestamp}-{md5}")
        try options.validate(capability: .objectKey)

        let preview = try options.resolve(filename: "photo.jpg", date: date, identifier: id, timeZone: utc)
        #expect(preview.filename == "photo-01234567-1735689599-\(FileSaveRule.sampleContentMD5).jpg")
        #expect(preview.objectKey == "1735689599/01234567/photo-01234567-1735689599-\(FileSaveRule.sampleContentMD5).jpg")

        let customMD5 = "900150983CD24FB0D6963F7D28E17F72"
        let actual = try options.resolve(filename: "photo.jpg", date: date, identifier: id,
                                         timeZone: TimeZone(secondsFromGMT: 8 * 3600)!, contentMD5: customMD5)
        #expect(actual.filename == "photo-01234567-1735689599-900150983cd24fb0d6963f7d28e17f72.jpg")
        #expect(actual.objectKey == "1735689599/01234567/photo-01234567-1735689599-900150983cd24fb0d6963f7d28e17f72.jpg")

        #expect(throws: FileSaveRuleError.self) {
            _ = try options.resolve(filename: "photo.jpg", date: date, identifier: id, timeZone: utc, contentMD5: "../bad")
        }
        #expect(throws: FileSaveRuleError.self) {
            _ = try options.resolve(filename: "photo.jpg", date: date, identifier: id, timeZone: utc, contentMD5: "short")
        }
    }
}
