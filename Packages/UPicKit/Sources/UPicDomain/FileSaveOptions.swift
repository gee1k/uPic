import UPicLocalization
import Foundation

/// A target's portable object naming preferences. These are raw names, not URLs.
public struct FileSaveOptions: Codable, Equatable, Sendable {
    public enum DirectoryMode: String, Codable, CaseIterable, Sendable { case root, byDate, custom }
    public enum NameMode: String, Codable, CaseIterable, Sendable { case random, originalWithRandom, original, custom }
    public var directoryMode: DirectoryMode
    public var nameMode: NameMode
    public var directoryTemplate: String
    public var nameTemplate: String

    public init(directoryMode: DirectoryMode = .byDate, nameMode: NameMode = .random,
                directoryTemplate: String = "{year}/{month}/{day}", nameTemplate: String = "{filename}-{random}") {
        self.directoryMode = directoryMode; self.nameMode = nameMode
        self.directoryTemplate = directoryTemplate; self.nameTemplate = nameTemplate
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.directoryMode == rhs.directoryMode && lhs.nameMode == rhs.nameMode
            && lhs.directoryTemplate.utf8.elementsEqual(rhs.directoryTemplate.utf8)
            && lhs.nameTemplate.utf8.elementsEqual(rhs.nameTemplate.utf8)
    }

    /// Check the rules this plugin can apply before requesting or staging files.
    /// Inactive templates are retained but ignored. Server-assigned names ignore all rules.
    public func validate(capability: FileSaveCapability) throws {
        try FileSaveRule.validate(self, capability: capability)
    }

    /// Resolve exactly once, after image processing determines the actual extension.
    /// `filename` is a filename, not a path. No URL encoding or normalization is applied.
    public func resolve(filename: String, date: Date, identifier: UUID, timeZone: TimeZone,
                        contentMD5: String? = nil) throws -> FileSaveLocation {
        try FileSaveRule.resolve(self, filename: filename, date: date, identifier: identifier,
                                 timeZone: timeZone, contentMD5: contentMD5)
    }
}

public struct FileSaveLocation: Equatable, Sendable {
    public let objectKey: String
    public let filename: String
    public init(objectKey: String, filename: String) { self.objectKey = objectKey; self.filename = filename }
}

public enum FileSaveRuleError: Error, LocalizedError, Equatable, Sendable {
    public enum Field: String, Sendable { case directory, name }
    case invalidTemplate(Field), unknownToken(Field), invalidPath(Field), tooLong(Field)
    case invalidFilename, invalidDate

    public var field: Field {
        switch self {
        case .invalidTemplate(let field), .unknownToken(let field), .invalidPath(let field), .tooLong(let field): field
        case .invalidFilename: .name
        case .invalidDate: .directory
        }
    }
    public var errorDescription: String? {
        let label = field == .directory ? L10n.tr("保存目录") : L10n.tr("文件名")
        switch self {
        case .invalidTemplate: return L10n.tr("\(label)模板的花括号不完整，请使用支持的变量。")
        case .unknownToken: return L10n.tr("\(label)模板包含不支持的变量。")
        case .invalidPath:
            return field == .directory
                ? L10n.tr("保存目录必须是相对路径，不能包含空路径段、上级路径或换行。")
                : L10n.tr("文件名不能为空，也不能包含斜杠、上级路径或换行。")
        case .tooLong: return L10n.tr("\(label)过长，请缩短文字或减少变量。")
        case .invalidFilename: return L10n.tr("原文件名无效，无法生成保存名称。")
        case .invalidDate: return L10n.tr("上传时间无效，无法生成保存目录。")
        }
    }
}

/// Pure naming rules shared by editor previews, validation and upload admission.
public enum FileSaveRule {
    public static let maximumFilenameBytes = 255
    public static let maximumObjectKeyBytes = 1024
    public static let sampleContentMD5 = "d41d8cd98f00b204e9800998ecf8427e"
    private static let tokens: Set<String> = [
        "year", "month", "day", "hour", "minute", "second",
        "filename", "random", "uuid",
        "shortid", "timestamp", "md5"
    ]

    public static func validate(_ options: FileSaveOptions, capability: FileSaveCapability) throws {
        guard capability != .serverAssigned else { return }
        var applicable = options
        if capability == .filename { applicable.directoryMode = .root }
        _ = try resolve(applicable, filename: "example.jpg", date: Date(timeIntervalSince1970: 0),
                        identifier: UUID(uuidString: "01234567-89AB-4CDE-8FAB-0123456789AB")!,
                        timeZone: TimeZone(secondsFromGMT: 0)!, contentMD5: sampleContentMD5)
    }

    public static func resolve(_ options: FileSaveOptions, filename: String, date: Date,
                               identifier: UUID, timeZone: TimeZone,
                               contentMD5: String? = nil) throws -> FileSaveLocation {
        guard !filename.isEmpty, filename != ".", filename != "..", filename.utf8.count <= maximumObjectKeyBytes,
              !filename.contains("/"), !filename.contains("\\"), !hasControl(filename) else { throw FileSaveRuleError.invalidFilename }
        guard date.timeIntervalSince1970.isFinite else { throw FileSaveRuleError.invalidDate }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let dateParts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard let year = dateParts.year, (1...9999).contains(year),
              let month = dateParts.month, let day = dateParts.day, let hour = dateParts.hour,
              let minute = dateParts.minute, let second = dateParts.second else { throw FileSaveRuleError.invalidDate }
        let suffix = (filename as NSString).pathExtension
        let stem = suffix.isEmpty ? filename : (filename as NSString).deletingPathExtension
        let uuid = identifier.uuidString.lowercased()
        let shortID = String(uuid.prefix(8))
        let timestamp = String(Int64(date.timeIntervalSince1970))
        let resolvedMD5: String
        if let contentMD5 {
            let normalized = contentMD5.lowercased()
            guard normalized.count == 32,
                  normalized.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw FileSaveRuleError.invalidFilename
            }
            resolvedMD5 = normalized
        } else {
            resolvedMD5 = sampleContentMD5
        }
        let values = ["year": String(format: "%04d", year), "month": String(format: "%02d", month),
                      "day": String(format: "%02d", day), "hour": String(format: "%02d", hour),
                      "minute": String(format: "%02d", minute), "second": String(format: "%02d", second),
                      "filename": stem, "random": uuid, "uuid": uuid,
                      "shortid": shortID, "timestamp": timestamp, "md5": resolvedMD5]
        let name: String
        switch options.nameMode {
        case .random: name = uuid
        case .originalWithRandom: name = stem + "-" + uuid
        case .original: name = stem
        case .custom: name = try render(options.nameTemplate, values: values, field: .name)
        }
        let uploadName = name + (suffix.isEmpty ? "" : "." + suffix)
        try validateComponent(name, field: .name)
        try validateComponent(uploadName, field: .name)
        let directory: String
        switch options.directoryMode {
        case .root: directory = ""
        case .byDate: directory = values["year"]! + "/" + values["month"]! + "/" + values["day"]!
        case .custom:
            directory = try render(options.directoryTemplate, values: values, field: .directory)
            guard !directory.isEmpty, !directory.hasPrefix("/"), !directory.hasPrefix("\\"),
                  directory.range(of: "^[A-Za-z]:", options: .regularExpression) == nil else { throw FileSaveRuleError.invalidPath(.directory) }
            for part in directory.split(separator: "/", omittingEmptySubsequences: false) {
                try validateComponent(String(part), field: .directory)
            }
        }
        let key = directory.isEmpty ? uploadName : directory + "/" + uploadName
        guard key.utf8.count <= maximumObjectKeyBytes else { throw FileSaveRuleError.tooLong(.directory) }
        return FileSaveLocation(objectKey: key, filename: uploadName)
    }

    private static func render(_ template: String, values: [String: String], field: FileSaveRuleError.Field) throws -> String {
        guard template.utf8.count <= maximumObjectKeyBytes else { throw FileSaveRuleError.tooLong(field) }
        var result = "", cursor = template.startIndex
        while cursor < template.endIndex {
            let character = template[cursor]
            if character == "{" {
                let start = template.index(after: cursor)
                guard let close = template[start...].firstIndex(of: "}"), !template[start..<close].contains("{") else {
                    throw FileSaveRuleError.invalidTemplate(field)
                }
                let token = String(template[start..<close])
                guard tokens.contains(token), let value = values[token] else { throw FileSaveRuleError.unknownToken(field) }
                result += value; cursor = template.index(after: close)
            } else {
                guard character != "}" else { throw FileSaveRuleError.invalidTemplate(field) }
                result.append(character); cursor = template.index(after: cursor)
            }
            guard result.utf8.count <= maximumObjectKeyBytes else { throw FileSaveRuleError.tooLong(field) }
        }
        return result
    }

    private static func hasControl(_ value: String) -> Bool { value.rangeOfCharacter(from: .controlCharacters) != nil }
    private static func validateComponent(_ value: String, field: FileSaveRuleError.Field) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value != ".", value != "..",
              !value.contains("/"), !value.contains("\\"), !hasControl(value) else { throw FileSaveRuleError.invalidPath(field) }
        guard value.utf8.count <= maximumFilenameBytes else { throw FileSaveRuleError.tooLong(field) }
    }
}
