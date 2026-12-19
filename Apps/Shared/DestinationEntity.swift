import UPicLocalization
import AppIntents
import Foundation
import UPicDomain
import UPicUI

/// Shortcuts persists only this identity and display data, never credentials or
/// a configuration snapshot. Execution resolves the ID in the current library.
struct DestinationEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "上传目标"
    static let defaultQuery = DestinationEntityQuery()

    let id: UUID
    @Property(title: "目标名称") var name: String
    @Property(title: "存储服务") var serviceName: String

    init(id: UUID, name: String, serviceName: String) {
        self.id = id
        self.name = name
        self.serviceName = serviceName
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(serviceName)")
    }
}

struct DestinationEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [DestinationEntity] {
        let choices = try await Self.choices()
        // Preserve the caller's identifier order. Omit deleted or other-account
        // targets so the system can ask the person to resolve the missing value.
        return identifiers.compactMap { id in choices.first { $0.id == id } }
    }

    func suggestedEntities() async throws -> [DestinationEntity] {
        try await Self.choices()
    }

    func entities(matching string: String) async throws -> [DestinationEntity] {
        let choices = try await Self.choices()
        let search = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return choices }
        return choices.filter {
            $0.name.localizedStandardContains(search) || $0.serviceName.localizedStandardContains(search)
        }
    }

    func defaultResult() async -> DestinationEntity? {
        // Suggestions may put the default first; never populate the new optional
        // parameter automatically and override an existing destinationName.
        nil
    }

    @MainActor private static func choices() async throws -> [DestinationEntity] {
        guard let model = AppEnvironment.model else { throw UPicError.message(L10n.tr("无法打开 uPic 资料库。")) }
        // Browsing targets is available independently of trial or Pro status.
        // Do not start the queue or refresh StoreKit to answer an entity query.
        await model.prepareAutomaticSync()
        let generation = try await model.store.accountGeneration()
        let snapshot = try await model.store.snapshot(expectedGeneration: generation)
        let packages = (try? await model.catalog.list()) ?? []
        let plugins = Dictionary(grouping: packages, by: \.manifest.id)
            .mapValues { $0.first }
        let result = DestinationSelection.suggested(defaultID: snapshot.preferences.defaultDestinationID,
                                                   destinations: snapshot.destinations).map { destination in
            DestinationEntity(id: destination.id, name: destination.name,
                serviceName: storageServiceDisplayName(for: destination, plugin: plugins[destination.pluginID] ?? nil))
        }
        // Catalog lookup suspends. Do not publish choices captured before an
        // account changed while the query was loading its display information.
        guard try await model.store.accountGeneration() == generation else {
            throw UPicError.message(L10n.tr("资料库正在切换，请重新打开目标列表。"))
        }
        return result
    }
}
