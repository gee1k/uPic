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
}
