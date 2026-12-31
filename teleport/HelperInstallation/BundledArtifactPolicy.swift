import Foundation

nonisolated struct BundledArtifactPolicy: Sendable {
    static let current = BundledArtifactPolicy(
        xraySHA256: "5c933aeb26ebe15cbe183c83dc37bf39200f70b190e95a72fba071e1b2e57ade"
    )

    let xraySHA256: String
}
