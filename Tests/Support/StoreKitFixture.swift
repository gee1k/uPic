import Foundation
import StoreKit
import StoreKitTest

/// A strictly local StoreKit environment shared by hosted and UI tests.
/// Every purchase caller must finish this preflight before invoking an app API.
/// Release targets never compile this file or bundle either test configuration.
@MainActor final class LocalStoreKitFixture {
    let session: SKTestSession
    // StoreKitTest controls one process-wide store. Reinitializing that store
    // for every hosted case races its asynchronous app-update connection.
    // Keep one control session and reset transactions/options between cases.
    private static var hostedSession: SKTestSession?
    #if os(macOS)
    nonisolated static let productID = "com.svend.uPic.macos.pro"
    nonisolated static let trialProductID = "com.svend.uPic.macos.trial7"
    private static let filename = "MacProFixture"
    #else
    nonisolated static let productID = "com.svend.uPic.ios.pro"
    nonisolated static let trialProductID = "com.svend.uPic.ios.trial7"
    private static let filename = "ProFixture"
    #endif

    /// UI tests run in a separate process, so their Product queries describe
    /// the runner rather than the app under test. In UI mode, validate the
    /// bundled configuration here and require the app's own metadata before
    /// any purchase action. Hosted tests retain the full StoreKit query below.
    init(forUserInterfaceTesting: Bool = false) async throws {
        let bundle = Bundle(for: LocalStoreKitFixture.self)
        guard let url = bundle.url(forResource: Self.filename, withExtension: "storekit") else {
            throw FixtureFailure("Missing local StoreKit configuration")
        }
        try Self.validateConfiguration(at: url)
        if !forUserInterfaceTesting, let active = Self.hostedSession {
            session = active
        } else {
            session = try SKTestSession(contentsOf: url)
            if !forUserInterfaceTesting { Self.hostedSession = session }
        }
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        try await session.setSimulatedError(nil, forAPI: .purchase)
        guard session.allTransactions().isEmpty else { throw FixtureFailure("Local transactions were not cleared") }
        if forUserInterfaceTesting { return }
        let products = try await Product.products(for: [Self.productID, Self.trialProductID])
        guard products.count == 2 else { throw FixtureFailure("Expected exactly two local fixture products") }
        for product in products {
            let trial = product.id == Self.trialProductID
            guard product.id == Self.productID || trial,
                  product.type == .nonConsumable,
                  product.price == (trial ? 0 : Decimal(string: "0.01")!),
                  product.displayName == (trial ? "7-day Trial TEST FIXTURE" : "uPic Pro TEST FIXTURE") else {
                throw FixtureFailure("Unexpected local product metadata: \(product.id)")
            }
        }
    }

    func reset() { session.clearTransactions(); session.resetToDefaultState() }

    static func validateApplicationProducts(_ value: String?) throws {
        guard let value, let data = value.data(using: .utf8),
              let products = try JSONSerialization.jsonObject(with: data) as? [String: [String: String]],
              products.count == 2 else {
            throw FixtureFailure("The app did not return exactly two local fixture products")
        }
        for (identifier, name, price) in [
            (productID, "uPic Pro TEST FIXTURE", "0.01"),
            (trialProductID, "7-day Trial TEST FIXTURE", "0")
        ] {
            guard products[identifier] == ["id": identifier, "name": name, "type": "NonConsumable", "price": price] else {
                throw FixtureFailure("The app returned unexpected StoreKit metadata for \(identifier)")
            }
        }
    }

    private static func validateConfiguration(at url: URL) throws {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        guard let configuration = object as? [String: Any],
              let products = configuration["products"] as? [[String: Any]], products.count == 2,
              let subscriptions = configuration["subscriptionGroups"] as? [Any], subscriptions.isEmpty,
              let nonRenewing = configuration["nonRenewingSubscriptions"] as? [Any], nonRenewing.isEmpty else {
            throw FixtureFailure("Unexpected local StoreKit configuration structure")
        }
        for (identifier, name, price) in [
            (productID, "uPic Pro TEST FIXTURE", "0.01"),
            (trialProductID, "7-day Trial TEST FIXTURE", "0")
        ] {
            let matches = products.filter { $0["productID"] as? String == identifier }
            guard matches.count == 1, let product = matches.first,
                  product["type"] as? String == "NonConsumable", product["displayPrice"] as? String == price,
                  product["familyShareable"] as? Bool == false,
                  let localizations = product["localizations"] as? [[String: String]],
                  localizations.count == 1, localizations[0]["locale"] == "en_US",
                  localizations[0]["displayName"] == name else {
                throw FixtureFailure("Unexpected local configuration metadata for \(identifier)")
            }
        }
    }

    private struct FixtureFailure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
