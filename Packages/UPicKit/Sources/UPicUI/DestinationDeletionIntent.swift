import Foundation
import UPicDomain

/// The confirmation belongs to the account shown when the user requested it.
/// Keep only presentation data, not a second copy of the target's credentials.
struct DestinationDeletionIntent {
    let id: UUID
    let name: String
    let generation: UUID

    init(destination: Destination, generation: UUID) {
        id = destination.id
        name = destination.name
        self.generation = generation
    }
}
