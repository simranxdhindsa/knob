import Foundation

/// Liked Songs: songs hearted in Knob, together with the Spotify Liked Songs import. Songs are
/// known by their Spotify or YouTube id, so a like follows a song into every playlist it is in.
/// A Spotify liked song unhearted here is only hidden in Knob, since Knob never changes Spotify.
/// Kept beside the playlist index, as likes.json.
@MainActor
final class KnobShiftLikes: ObservableObject {
    static let shared = KnobShiftLikes()

    struct Saved: Codable, Equatable {
        var liked: Set<String> = []
        /// Spotify liked songs unhearted in Knob.
        var hidden: Set<String> = []
    }

    @Published private(set) var saved: Saved

    private let file: URL

    init(file: URL = KnobShiftPlaylists.root.appendingPathComponent("likes.json")) {
        self.file = file
        guard let data = try? Data(contentsOf: file) else { saved = Saved(); return }
        if let decoded = try? JSONDecoder().decode(Saved.self, from: data) {
            saved = decoded
        } else {
            // Damaged: kept aside rather than overwritten by the next heart, so no like is lost.
            saved = Saved()
            try? FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent("likes-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
        }
    }

    /// Whether the song is liked, here or on Spotify.
    func isLiked(_ id: String, spotify: Set<String>) -> Bool {
        saved.liked.contains(id) || (spotify.contains(id) && !saved.hidden.contains(id))
    }

    func toggle(_ id: String, spotify: Set<String>) {
        if isLiked(id, spotify: spotify) {
            saved.liked.remove(id)
            if spotify.contains(id) { saved.hidden.insert(id) }
        } else {
            saved.hidden.remove(id)
            if !spotify.contains(id) { saved.liked.insert(id) }
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(saved).write(to: file, options: .atomic)
    }
}

extension KnobShiftModel {
    /// Every song id in the Spotify Liked Songs import.
    var spotifyLikedIds: Set<String> {
        Set(playlists.filter { $0.kind == .liked }.flatMap(\.spotifyOrder))
    }

    /// The song id of a song in the queue, when it came from Spotify or YouTube.
    func songId(of track: Track) -> String? {
        KnobShiftPlaylists.songId(inFileName: track.url.deletingPathExtension().lastPathComponent)
    }

    /// One song: a list of hearts reads `spotifyLikedIds` once and asks KnobShiftLikes itself.
    func isLiked(_ id: String) -> Bool { KnobShiftLikes.shared.isLiked(id, spotify: spotifyLikedIds) }

    func toggleLike(_ id: String) {
        KnobShiftLikes.shared.toggle(id, spotify: spotifyLikedIds)
        log("LIBRARY", "\(isLiked(id) ? "Liked" : "No longer liked"): \(id).")
    }

    /// Liked Songs, from every playlist, each song once.
    func likedSongs() -> [KnobShiftPlaylistSong] {
        let spotify = spotifyLikedIds
        return allPlaylistSongs().filter { KnobShiftLikes.shared.isLiked($0.id, spotify: spotify) }
    }

    /// Plays the songs straight after the one playing, adding them first if they are not queued.
    /// As with Play Now, it moves as soon as it is ready, while the rest keep preparing.
    func playNext(_ songs: [KnobShiftPlaylistSong]) async {
        let urls = songs.compactMap(\.url)
        guard !urls.isEmpty, !isMirroring else { return }
        enqueueFiles(urls)
        let waiting = Task { await processPending() }
        let wanted = Set(urls.map { $0.standardizedFileURL.path })
        for _ in 0..<200 {
            let ready = tracks.filter { wanted.contains($0.url.standardizedFileURL.path) }
            if !ready.isEmpty {
                playNext(ids: Set(ready.map(\.id)))
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await waiting.value
    }

    /// Playlists as the library lists them: a song added on its own from a link is not a
    /// playlist, so it only shows while it downloads and then lives in All Songs.
    var libraryPlaylists: [KnobShiftPlaylist] {
        playlists.filter { playlist in
            guard playlist.kind == .song else { return true }
            let count = playlistCount(playlist)
            return count.total == 0 || count.ready < count.total
        }
    }
}
