import Foundation
import Testing
import UPicDomain

struct OutputFormatTests {
    @Test func markdownKeepsFilenameBracketsAndURLParenthesesInsideOneImage() {
        let result = OutputFormat.markdown.render(url: "https://example.com/a(b)<c>.png?x=1&y=2", filename: "[test]\\image.png")
        #expect(result == #"![\[test\]\\image.png](<https://example.com/a(b)%3Cc%3E.png?x=1&y=2>)"#)
    }

    @Test func htmlEscapesBothAttributeValuesWithoutDoubleEscapingGeneratedEntities() {
        let result = OutputFormat.html.render(url: "https://example.com/x?x=\"<&y=>", filename: "\"><script>&.png")
        #expect(result == "<img src=\"https://example.com/x?x=&quot;&lt;&amp;y=&gt;\" alt=\"&quot;&gt;&lt;script&gt;&amp;.png\" />")
    }

    @Test func customTemplateDoesNotReinterpretTokensInsideFilenameOrURL() {
        let result = OutputFormat.custom.render(url: "https://example.com/{filename}", filename: "{url}.png",
                                               template: "{filename}|{url}|{filename}|{unknown}")
        #expect(result == "{url}.png|https://example.com/{filename}|{url}.png|{unknown}")
        #expect(OutputFormat.url.render(url: "https://example.com/a%20b?q=1&x=2", filename: "ignored") == "https://example.com/a%20b?q=1&x=2")
    }

    @Test func emptyLegacyCustomTemplatesRecoverTheOriginalURL() {
        let url = "https://example.com/a%20b.png?x=1&y=2"
        for template in ["", " ", "\t\r\n", "\u{00A0}\u{3000}"] {
            #expect(!OutputFormat.isValidCustomTemplate(template))
            #expect(OutputFormat.custom.render(url: url, filename: "photo.jpg", template: template) == url)
        }
        // A valid filename-only template can still render empty for old records
        // with no filename. The final result must also retain the usable URL.
        #expect(OutputFormat.custom.render(url: url, filename: "", template: "{filename}") == url)
    }

    @Test func customTemplateValidationDoesNotRewriteUserFormattingOrRequireTokens() {
        let url = "https://example.com/photo.jpg"
        for template in ["literal", "{unknown}", "  {filename}\n{url}\t", "文件：{filename}"] {
            #expect(OutputFormat.isValidCustomTemplate(template))
        }
        #expect(OutputFormat.custom.render(url: url, filename: "photo.jpg", template: "  {filename}\n{url}\t") == "  photo.jpg\nhttps://example.com/photo.jpg\t")
        #expect(OutputFormat.custom.render(url: url, filename: "photo.jpg", template: "literal") == "literal")
        #expect(OutputFormat.custom.render(url: url, filename: "photo.jpg", template: "{unknown}") == "{unknown}")
    }

    @Test func uncertainAndCancelledAreTerminalSoQueueCannotSilentlyResumeThem() {
        #expect(UploadState.uncertain.isTerminal)
        #expect(UploadState.cancelled.isTerminal)
        #expect(!UploadState.uploading.isTerminal)
        #expect(!UploadState.finishing.isTerminal)
    }

    @Test func urlPathEncodingEncodesUnsafeSegmentsWithoutDoubleEncodingOrTouchingQuery() {
        let raw = "https://cdn.example.com:8443/2026/旅行 照片 (1)/a%20b/100% done.png?x=1&name=测试#frag"
        let expected = "https://cdn.example.com:8443/2026/%E6%97%85%E8%A1%8C%20%E7%85%A7%E7%89%87%20%281%29/a%20b/100%25%20done.png?x=1&name=测试#frag"
        #expect(OutputFormat.formatURL(raw, encodeURLPath: true) == expected)
        #expect(OutputFormat.url.render(url: raw, filename: "done.png", encodeURLPath: true) == expected)
        #expect(OutputFormat.markdown.render(url: raw, filename: "done.png", encodeURLPath: true) == "![done.png](<\(expected)>)")
        #expect(OutputFormat.url.render(url: raw, filename: "done.png", encodeURLPath: false) == raw)
        #expect(OutputFormat.formatURL("https://cdn.example.com?a=1", encodeURLPath: true) == "https://cdn.example.com?a=1")
    }

    @Test func urlSuffixAppendsCleanlyForQueryStylePathStyleAndFragments() {
        let base = "https://cdn.example.com/2026/photo.jpg"
        #expect(OutputFormat.url.render(url: base, filename: "photo.jpg", urlSuffix: "?x-oss-process=image/format,webp")
                == "https://cdn.example.com/2026/photo.jpg?x-oss-process=image/format,webp")
        #expect(OutputFormat.url.render(url: base + "?token=abc", filename: "photo.jpg", urlSuffix: "?x-oss-process=image/format,webp")
                == "https://cdn.example.com/2026/photo.jpg?token=abc&x-oss-process=image/format,webp")
        #expect(OutputFormat.url.render(url: base + "#top", filename: "photo.jpg", urlSuffix: "?x-oss-process=image/format,webp")
                == "https://cdn.example.com/2026/photo.jpg?x-oss-process=image/format,webp#top")
        #expect(OutputFormat.url.render(url: base, filename: "photo.jpg", urlSuffix: "!webp")
                == "https://cdn.example.com/2026/photo.jpg!webp")
        #expect(OutputFormat.url.render(url: base + "?sign=1#sec", filename: "photo.jpg", urlSuffix: "!webp")
                == "https://cdn.example.com/2026/photo.jpg!webp?sign=1#sec")
        #expect(OutputFormat.url.render(url: base, filename: "photo.jpg", urlSuffix: "&w=800")
                == "https://cdn.example.com/2026/photo.jpg?w=800")
        #expect(OutputFormat.html.render(url: "https://cdn.example.com/旅行 照片.jpg", filename: "旅行 照片.jpg",
                                        encodeURLPath: true, urlSuffix: "?x-oss-process=image/format,webp")
                == "<img src=\"https://cdn.example.com/%E6%97%85%E8%A1%8C%20%E7%85%A7%E7%89%87.jpg?x-oss-process=image/format,webp\" alt=\"旅行 照片.jpg\" />")
        #expect(OutputFormat.custom.render(url: "https://cdn.example.com/a b.jpg", filename: "a b.jpg",
                                          template: "[img]{url}[/img]", encodeURLPath: true, urlSuffix: "-slim")
                == "[img]https://cdn.example.com/a%20b.jpg-slim[/img]")
    }

    @Test func backwardCompatibleDecodingForNewModelFields() throws {
        // Legacy ImageOptions without outputFormat
        let legacyImageJSON = #"{"maximumDimension":1200,"jpegQuality":0.8,"convertHEICToJPEG":true,"removeLocation":true}"#
        let decodedImage = try JSONDecoder().decode(ImageOptions.self, from: Data(legacyImageJSON.utf8))
        #expect(decodedImage.outputFormat == .original)
        #expect(decodedImage.convertHEICToJPEG == true)
        #expect(decodedImage.isActive == true)
        #expect(ImageOptions().isActive == false)
        #expect(ImageOptions(outputFormat: .avif).isActive == true)

        // Legacy AppPreferences without encodeURLPath / customOutputTemplates
        let prefs = AppPreferences(outputFormat: .markdown, outputTemplate: "{url}", copyAfterUpload: false, thumbnailBudgetBytes: 512)
        var prefsDict = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(prefs)) as? [String: Any])
        prefsDict.removeValue(forKey: "encodeURLPath")
        prefsDict.removeValue(forKey: "customOutputTemplates")
        let decodedPrefs = try JSONDecoder().decode(AppPreferences.self, from: JSONSerialization.data(withJSONObject: prefsDict))
        #expect(decodedPrefs.encodeURLPath == false)
        #expect(decodedPrefs.customOutputTemplates.isEmpty)

        // Legacy Destination without urlSuffix
        let destination = Destination(name: "OSS", pluginID: "app.upic.oss")
        var destDict = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(destination)) as? [String: Any])
        destDict.removeValue(forKey: "urlSuffix")
        let decodedDest = try JSONDecoder().decode(Destination.self, from: JSONSerialization.data(withJSONObject: destDict))
        #expect(decodedDest.urlSuffix == "")

        // Legacy UploadRecord without originalByteCount / uploadedByteCount / remoteKey
        let record = UploadRecord(destinationID: destination.id, destinationName: "OSS", pluginID: "app.upic.oss",
                                  filename: "a.png", mimeType: "image/png", byteCount: 100, url: "https://example.com/a.png")
        var recDict = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        recDict.removeValue(forKey: "originalByteCount")
        recDict.removeValue(forKey: "uploadedByteCount")
        recDict.removeValue(forKey: "remoteKey")
        let decodedRecord = try JSONDecoder().decode(UploadRecord.self, from: JSONSerialization.data(withJSONObject: recDict))
        #expect(decodedRecord.originalByteCount == nil)
        #expect(decodedRecord.uploadedByteCount == nil)
        #expect(decodedRecord.remoteKey == nil)

        // OutputTemplatePreset byte-level equality and PreferenceChange tracking
        let presetA = OutputTemplatePreset(id: UUID(), name: "café", template: "![{filename}]({url})")
        let presetB = OutputTemplatePreset(id: presetA.id, name: "cafe\u{301}", template: "![{filename}]({url})")
        #expect(presetA != presetB)
        var updatedPrefs = prefs
        updatedPrefs.encodeURLPath = true
        updatedPrefs.customOutputTemplates = [presetA]
        let changes = PreferenceChange.changes(from: prefs, to: updatedPrefs)
        #expect(changes == [.encodeURLPath(true), .customOutputTemplates([presetA])])
    }
}
