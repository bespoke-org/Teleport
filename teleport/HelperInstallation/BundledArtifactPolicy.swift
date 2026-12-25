import Foundation

nonisolated struct BundledArtifactPolicy: Sendable {
    static let current = BundledArtifactPolicy(
        xraySHA256: "efaff6f972db33d71ea8ff7202cc5cdacff2b16047b6d249d80771a779e3fc80"
    )

    let xraySHA256: String
}
