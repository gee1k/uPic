import Foundation
import Testing
@testable import UPicLocalization

struct LocalizationTests {
    private func bundle(_ language: String) throws -> Bundle {
        // SwiftPM's native/llbuild resource processor lowercases .lproj directory names
        // (zh-hans.lproj), while Xcode and Swift Build preserve BCP-47 casing (zh-Hans.lproj).
        // Resolve through the bundle's localization list while still requiring an exact
        // case-insensitive match so a missing localization cannot silently fall back to English.
        let localization = try #require(
            L10n.resourceBundle.localizations.first { $0.caseInsensitiveCompare(language) == .orderedSame }
        )
        let url = try #require(L10n.resourceBundle.url(forResource: localization, withExtension: "lproj"))
        return try #require(Bundle(url: url))
    }

    @Test func bothLanguagesRenderActionsAndDynamicText() throws {
        let en = try bundle("en"), zh = try bundle("zh-Hans")
        #expect(L10n.render("上传", bundle: en) == "Upload")
        #expect(L10n.render("上传", bundle: zh) == "上传")
        #expect(L10n.render("质量 \(85)%", bundle: en) == "Quality: 85%")
        #expect(L10n.render("质量 \(85)%", bundle: zh) == "质量 85%")
        #expect(L10n.render("删除“\("测试 100% %@.png")”", bundle: en) == "Delete “测试 100% %@.png”")
    }

    @Test func unknownPluginMetadataAndPercentCharactersRemainIntact() throws {
        let en = try bundle("en")
        #expect(L10n.render("Third-party 100% %@ plugin", bundle: en) == "Third-party 100% %@ plugin")
        #expect(L10n.render("Unknown \("%d") / \(42)", bundle: en) == "Unknown %d / 42")
    }

    @Test func catalogsHaveMatchingKeysAndSafeFormatArguments() throws {
        func catalog(_ language: String) throws -> [String: String] {
            let url = try #require(try bundle(language).url(forResource: "Localizable", withExtension: "strings"))
            let data = try Data(contentsOf: url)
            return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
        }
        let en = try catalog("en"), zh = try catalog("zh-Hans")
        #expect(en.count > 700)
        #expect(Set(en.keys) == Set(zh.keys))
        for (key, translated) in en {
            let source = try #require(zh[key])
            // Ignore escaped percent signs; interpolations must neither disappear
            // nor introduce a printf directive with an incompatible argument type.
            let keyFormat = key.replacingOccurrences(of: "%%", with: "")
            let translatedFormat = translated.replacingOccurrences(of: "%%", with: "")
            #expect(keyFormat.components(separatedBy: "%@").count == translatedFormat.components(separatedBy: "%@").count)
            #expect(!translatedFormat.replacingOccurrences(of: "%@", with: "").contains("%"))
            #expect(source == key)
        }
        // Complete sentences must not leak stray trailing spaces or missing
        // inter-sentence spaces in English.
        let completeKeys = [
            "已恢复「%@」版本 %@。请核对权限后信任此版本。",
            "已恢复「%@」版本 %@。请核对权限后信任此版本。插件仍处于停用状态。",
            "已恢复「%@」版本 %@。插件仍处于停用状态，已有任务的原有授权保持不变。",
            "已恢复「%@」版本 %@。原有授权保持不变，请返回上传页查看原任务状态。",
            "已选择版本 %@，插件仍处于停用状态，自动更新保持关闭。已有任务仍使用各自固定的版本。",
            "新上传已改用版本 %@，自动更新已关闭。已有任务仍使用各自固定的版本，损坏的旧版本仍需恢复原包。启用后可在插件详情中确认更新来源。",
            "新上传已改用版本 %@，自动更新已关闭。已有任务仍使用各自固定的版本，损坏的旧版本仍需恢复原包。更新来源尚未保存，请在插件详情中重试。",
            "显示%@",
            "隐藏%@"
        ]
        for key in completeKeys {
            let value = try #require(en[key])
            #expect(value == value.trimmingCharacters(in: .whitespacesAndNewlines))
            #expect(!value.contains(".A") && !value.contains(".T") && !value.contains(".R"))
        }
        let enBundle = try bundle("en")
        #expect(L10n.render("显示\("API Key")", bundle: enBundle) == "Show API Key")
        #expect(L10n.render("隐藏\("API Key")", bundle: enBundle) == "Hide API Key")
        #expect(L10n.render("此插件需要当前 uPic 尚未提供的运行时能力（\(["a", "b"].joined(separator: L10n.render("、", bundle: enBundle)))），请更新 uPic 后重试。", bundle: enBundle)
            .contains("(a, b)"))
    }
}
