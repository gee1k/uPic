import Foundation

/// Localizes presentation copy without changing stored names, identifiers or plugin protocols.
public enum L10n {
    /// The language actually selected by the host's resources, including its English fallback.
    public static var language: String { resourceBundle.preferredLocalizations.first ?? "en" }
    /// A format key and its display arguments. Interpolations always use object placeholders.
    public struct Message: ExpressibleByStringLiteral, ExpressibleByStringInterpolation, Sendable {
        let key: String
        let arguments: [String]

        public init(stringLiteral value: String) {
            key = value.replacingOccurrences(of: "%", with: "%%")
            arguments = []
        }

        public init(stringInterpolation: StringInterpolation) {
            key = stringInterpolation.key
            arguments = stringInterpolation.arguments
        }

        public struct StringInterpolation: StringInterpolationProtocol {
            var key = ""
            var arguments: [String] = []

            public init(literalCapacity: Int, interpolationCount: Int) {
                key.reserveCapacity(literalCapacity)
                arguments.reserveCapacity(interpolationCount)
            }

            public mutating func appendLiteral(_ literal: String) {
                key += literal.replacingOccurrences(of: "%", with: "%%")
            }

            public mutating func appendInterpolation<T>(_ value: T) {
                key += "%@"
                arguments.append(String(describing: value))
            }
        }
    }

    /// Uses the app's preferred language, with English as the fallback localization.
    public static func tr(_ message: Message) -> String {
        render(message, bundle: .module)
    }

    /// Localizes dynamic host labels. Plugin-owned copy uses PluginPackage.localizedManifest.
    /// Unknown keys are preserved literally.
    public static func text(_ key: String) -> String {
        tr(Message(stringLiteral: key))
    }

    static var resourceBundle: Bundle { .module }

    static func render(_ message: Message, bundle: Bundle) -> String {
        let format = bundle.localizedString(forKey: message.key, value: message.key, table: "Localizable")
        return String(format: format, locale: Locale.current, arguments: message.arguments)
    }
}
