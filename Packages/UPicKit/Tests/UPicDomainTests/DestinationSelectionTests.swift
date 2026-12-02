import Foundation
import Testing
import UPicDomain

struct DestinationSelectionTests {
    @Test func explicitIdentitySelectsAmongDuplicateNamesAndOverridesLegacyNameAndDefault() throws {
        let first = Destination(name: "R2", pluginID: "test.first")
        let second = Destination(name: "R2", pluginID: "test.second")
        let legacy = Destination(name: "Legacy", pluginID: "test.legacy")
        #expect(try DestinationSelection.resolve(targetID: second.id, name: legacy.name,
            defaultID: first.id, destinations: [first, second, legacy]) == second)
    }

    @Test func identitySurvivesRenameAndReadsTheCurrentConfiguration() throws {
        var changed = Destination(name: "Old name", pluginID: "test.first", configuration: ["bucket": "old"])
        let chosenID = changed.id
        changed.name = "New name"
        changed.configuration["bucket"] = "new"
        changed.revision = UUID()
        #expect(try DestinationSelection.resolve(targetID: chosenID, name: "Old name", defaultID: nil,
            destinations: [changed]) == changed)
    }

    @Test func missingOrDeletedExplicitIdentityNeverFallsBackToANameOrDefault() {
        let available = Destination(name: "R2", pluginID: "test.first")
        let deleted = Destination(name: "R2", pluginID: "test.second", deletedAt: .now)
        for id in [UUID(), deleted.id] {
            #expect(throws: DestinationSelection.Failure.identifiedDestinationNotFound) {
                try DestinationSelection.resolve(targetID: id, name: available.name, defaultID: available.id,
                    destinations: [available, deleted])
            }
        }
    }

    @Test func suggestionsPreferDefaultRetainDuplicatesAndExcludeDeletedTargets() {
        let first = Destination(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "R2", pluginID: "test.first")
        let second = Destination(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, name: "R2", pluginID: "test.second")
        let preferred = Destination(name: "Z default", pluginID: "test.third")
        let deleted = Destination(name: "A deleted", pluginID: "test.fourth", deletedAt: .now)
        for input in [[deleted, second, preferred, first], [first, preferred, second, deleted]] {
            #expect(DestinationSelection.suggested(defaultID: preferred.id, destinations: input).map(\.id)
                == [preferred.id, first.id, second.id])
            #expect(DestinationSelection.suggested(defaultID: deleted.id, destinations: input).map(\.id)
                == [first.id, second.id, preferred.id])
        }
    }

    @Test func explicitUniqueNameWinsOverDefaultAndKeepsCapturedConfiguration() throws {
        let first = Destination(name: "照片", pluginID: "test.first", configuration: ["bucket": "photos"])
        let other = Destination(name: "文件", pluginID: "test.other")
        let chosen = try DestinationSelection.resolve(name: "照片", defaultID: other.id, destinations: [other, first])
        #expect(chosen == first)
    }

    @Test func equalNamesAreRejectedRegardlessOfOrderOrDefault() {
        let first = Destination(name: "R2", pluginID: "test.first")
        let second = Destination(name: "R2", pluginID: "test.second")
        for values in [[first, second], [second, first]] {
            #expect(throws: DestinationSelection.Failure.ambiguousName) {
                try DestinationSelection.resolve(name: "R2", defaultID: first.id, destinations: values)
            }
        }
    }

    @Test func defaultUsesIdentityEvenWhenNamesMatch() throws {
        let first = Destination(name: "R2", pluginID: "test.first")
        let second = Destination(name: "R2", pluginID: "test.second")
        #expect(try DestinationSelection.resolve(name: nil, defaultID: second.id, destinations: [first, second]) == second)
    }

    @Test func unknownNameDoesNotFallBackToDefault() {
        let destination = Destination(name: "R2", pluginID: "test.first")
        for name in ["missing", "", "   "] {
            #expect(throws: DestinationSelection.Failure.namedDestinationNotFound) {
                try DestinationSelection.resolve(name: name, defaultID: destination.id, destinations: [destination])
            }
        }
    }

    @Test func deletedTargetCannotBeChosenOrCauseAmbiguity() throws {
        let active = Destination(name: "R2", pluginID: "test.first")
        let deleted = Destination(name: "R2", pluginID: "test.second", deletedAt: .now)
        #expect(try DestinationSelection.resolve(name: "R2", defaultID: nil, destinations: [active, deleted]) == active)
        #expect(throws: DestinationSelection.Failure.defaultDestinationNotFound) {
            try DestinationSelection.resolve(name: nil, defaultID: deleted.id, destinations: [active, deleted])
        }
    }

    @Test func missingDefaultDoesNotBorrowFirstTarget() {
        let destination = Destination(name: "R2", pluginID: "test.first")
        for id: UUID? in [nil, UUID()] {
            #expect(throws: DestinationSelection.Failure.defaultDestinationNotFound) {
                try DestinationSelection.resolve(name: nil, defaultID: id, destinations: [destination])
            }
        }
    }
}
