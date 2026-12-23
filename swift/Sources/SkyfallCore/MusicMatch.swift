import Foundation

// ---------------------------------------------------------------------------
// What "play ..." means in a music library
//
// People leave out words, add some, and dictation misspells names: "my
// favourite songs" is the playlist Favourite Songs, "artic monkeys" the band.
// Exact names win over near ones, near ones over parts of a name.
// ---------------------------------------------------------------------------

public struct MusicLibrary: Sendable {
    public struct Track: Sendable {
        public var id, name, artist, album, genre: String
        public init(id: String, name: String, artist: String, album: String, genre: String) {
            (self.id, self.name, self.artist, self.album, self.genre) = (id, name, artist, album, genre)
        }
    }
    public struct Playlist: Sendable {
        public var id, name: String
        public init(id: String, name: String) { (self.id, self.name) = (id, name) }
    }
    public var playlists: [Playlist]
    public var tracks: [Track]
    public init(playlists: [Playlist], tracks: [Track]) { (self.playlists, self.tracks) = (playlists, tracks) }
}

public enum MusicPick: Equatable, Sendable {
    case playlist(id: String)
    /// Any of these fits; one of them, by chance, is as good as another.
    case tracks(ids: [String])
}

/// Lowercased words without accents, small words and spelling differences.
private func plainName(_ text: String) -> String {
    let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en"))
        .replacingOccurrences(of: "&", with: " and ").replacingOccurrences(of: "\u{2019}", with: "").replacingOccurrences(of: "'", with: "")
    var parts = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    while parts.count > 1, let first = parts.first, ["the", "my", "a", "some"].contains(first) { parts.removeFirst() }
    return parts.map { ["favourite": "favorite", "favourites": "favorites"][$0] ?? $0 }.joined(separator: " ")
}

/// "artic monkeys" for "arctic monkeys": one slip, or two in a long name.
private func isNear(_ a: String, _ b: String) -> Bool {
    let length = min(a.count, b.count)
    guard length >= 5, abs(a.count - b.count) <= 2 else { return false }
    // "Replay 2025" is not a slip of "Replay 2026".
    guard a.filter(\.isNumber) == b.filter(\.isNumber) else { return false }
    return editDistance(a, b) <= (length >= 9 ? 2 : 1)
}

private func holds(_ name: String, _ wanted: String) -> Bool { " \(name) ".contains(" \(wanted) ") }

public func pickMusic(_ wanted: String, by performer: String?, in library: MusicLibrary) -> MusicPick? {
    let full = plainName(wanted)
    guard !full.isEmpty else { return nil }
    // "Christmas music" may be the genre Christmas, "replay 2026 playlist" the list.
    var names = [full]
    for kind in [" playlist", " songs", " song", " music", " album", " tracks"] where full.hasSuffix(kind) {
        names.append(String(full.dropLast(kind.count)))
    }
    let tracks = library.tracks.map {
        (id: $0.id, name: plainName($0.name), artist: plainName($0.artist), album: plainName($0.album), genre: plainName($0.genre))
    }
    func ids(_ fits: ((id: String, name: String, artist: String, album: String, genre: String)) -> Bool) -> MusicPick? {
        let found = tracks.filter(fits).map(\.id)
        return found.isEmpty ? nil : .tracks(ids: found)
    }

    if let performer {
        let by = plainName(performer)
        let theirs = tracks.filter { holds($0.artist, by) || isNear($0.artist, by) }
        for same in [{ $0 == $1 }, isNear, holds] as [(String, String) -> Bool] {
            if let hit = theirs.first(where: { same($0.name, full) }) { return .tracks(ids: [hit.id]) }
        }
        let album = theirs.filter { $0.album == full }.map(\.id)
        return album.isEmpty ? nil : .tracks(ids: album)
    }

    let lists = library.playlists.map { (id: $0.id, name: plainName($0.name)) }
    for same in [{ $0 == $1 }, isNear] as [(String, String) -> Bool] {
        for name in names {
            if let list = lists.first(where: { same($0.name, name) }) { return .playlist(id: list.id) }
            if let pick = ids({ same($0.artist, name) }) { return pick }
            if let track = tracks.first(where: { same($0.name, name) }) { return .tracks(ids: [track.id]) }
            if let pick = ids({ same($0.album, name) || same($0.genre, name) }) { return pick }
        }
    }
    // Part of a name. "My replay" is the last one of them.
    for name in names where name.count >= 4 {
        if let list = lists.filter({ holds($0.name, name) }).max(by: { $0.name < $1.name }) { return .playlist(id: list.id) }
        if let pick = ids({ holds($0.artist, name) }) { return pick }
        if let track = tracks.first(where: { holds($0.name, name) }) { return .tracks(ids: [track.id]) }
    }
    return nil
}
