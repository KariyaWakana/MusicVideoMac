import Foundation

/// Reordering is not retagging. Physical disc changes remain an explicit edit;
/// hidden intervals move as one unit unless their individual rows are expanded.
enum AlbumTrackEditor {
    static func blocks(_ meta: AlbumMetadata, showBlankTracks: Bool) -> [Range<Int>] {
        var result: [Range<Int>] = []; var index = 0
        while index < meta.tracks.count {
            let block = !showBlankTracks && meta.tracks[index].isCoverOnly ? meta.blankRun(at: index) : index..<(index + 1)
            result.append(block); index = block.upperBound
        }
        return result
    }

    static func canMove(_ meta: AlbumMetadata, rows: IndexSet, to destination: Int, showBlankTracks: Bool) -> Bool {
        let blocks = blocks(meta, showBlankTracks: showBlankTracks)
        guard !rows.isEmpty, (0...blocks.count).contains(destination), rows.allSatisfy({ blocks.indices.contains($0) }) else { return false }
        let indices = rows.flatMap { Array(blocks[$0]) }
        let discs = Set(indices.map { meta.tracks[$0].discNumber ?? 1 })
        guard discs.count == 1, let disc = discs.first else { return false }
        let insertion = destination == blocks.count ? meta.tracks.count : blocks[destination].lowerBound
        let lower = indices.min()!, upper = indices.max()! + 1
        let crossed = min(insertion, lower)..<max(upper, insertion)
        return crossed.allSatisfy { (meta.tracks[$0].discNumber ?? 1) == disc }
    }

    @discardableResult
    static func move(_ meta: inout AlbumMetadata, rows: IndexSet, to destination: Int, showBlankTracks: Bool) -> Bool {
        guard canMove(meta, rows: rows, to: destination, showBlankTracks: showBlankTracks) else { return false }
        let groups = blocks(meta, showBlankTracks: showBlankTracks)
        let selected = Set(rows.flatMap { Array(groups[$0]) })
        let insertion = destination == groups.count ? meta.tracks.count : groups[destination].lowerBound
        let moving = meta.tracks.indices.filter { selected.contains($0) }.map { meta.tracks[$0] }
        var remaining = meta.tracks.indices.filter { !selected.contains($0) }.map { meta.tracks[$0] }
        let adjusted = insertion - selected.filter { $0 < insertion }.count
        remaining.insert(contentsOf: moving, at: adjusted)
        meta.tracks = remaining
        return true
    }

    static func adjacentMove(_ meta: AlbumMetadata, trackID: UUID, direction: Int, showBlankTracks: Bool) -> (rows: IndexSet, destination: Int)? {
        guard [-1, 1].contains(direction), let index = meta.tracks.firstIndex(where: { $0.id == trackID }) else { return nil }
        let groups = blocks(meta, showBlankTracks: showBlankTracks)
        guard let row = groups.firstIndex(where: { $0.contains(index) }), groups.indices.contains(row + direction) else { return nil }
        let rows = IndexSet(integer: row), destination = direction < 0 ? row - 1 : row + 2
        return canMove(meta, rows: rows, to: destination, showBlankTracks: showBlankTracks) ? (rows, destination) : nil
    }
}
