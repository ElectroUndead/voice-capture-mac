import Foundation

/// Bridge-процесс не должен брать общий замок: он не использует хоткей и вставку.
enum SingleInstancePolicy {
    static let bridgeArgument = LocalServerCompat.bridgeArgument

    static func shouldAcquireLock(_ arguments: [String]) -> Bool {
        !arguments.contains(bridgeArgument)
    }
}
