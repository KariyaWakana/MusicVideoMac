import Foundation

enum AlbumTransitionAction {
    case open(AlbumOpenTarget)
    case close
    case replace(PreparedAlbum)
}

enum AlbumTransitionDecision { case save, discard, cancel }

struct AlbumTransitionRequest: Identifiable {
    let id = UUID()
    let origin: UUID
    let action: AlbumTransitionAction
    var isClosing: Bool { if case .close = action { return true }; return false }
}

struct PendingOpticalAlbum: Identifiable {
    let id = UUID()
    let origin: UUID
    let prepared: PreparedAlbum
    let authorized: AlbumEditSnapshot
    var isRipping = false
}
