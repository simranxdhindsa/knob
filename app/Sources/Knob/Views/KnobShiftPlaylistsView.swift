import SwiftUI

/// The Library, in the queue's place from the queue's library button: All Songs and Liked Songs,
/// then every Spotify and YouTube playlist and album (a song added on its own lives in All Songs),
/// and once one is opened its songs, with Play all, Add all and a plus on each song. Imports and syncs fill playlists rather than the queue, so this is where their songs are
/// picked. On the Mac the list is the playlist rows with Update, Retry and Remove
/// (KnobShiftPlaylistRows); the iPhone, which gets its songs by syncing, lists them plainly.
struct KnobShiftPlaylistsView: View {
    @ObservedObject var model: KnobShiftModel
    var onSpotify: () -> Void = {}
    var onYouTube: () -> Void = {}
    @State private var openId: String?
    @Environment(\.surface) private var surface

    var body: some View {
        Group {
            if openId == Self.allSongs || openId == Self.liked {
                KnobShiftPlaylistDetail(model: model, playlist: nil, liked: openId == Self.liked) {
                    withAnimation(Motion.gentle) { openId = nil }
                }
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            } else if let playlist = model.playlists.first(where: { $0.id == openId }) {
                KnobShiftPlaylistDetail(model: model, playlist: playlist) {
                    withAnimation(Motion.gentle) { openId = nil }
                }
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            } else if model.playlists.isEmpty && model.removedPlaylists.isEmpty {
                Text(Self.emptyHint)
                    .font(.system(size: 11)).foregroundStyle(surface.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, 4)
            } else {
                VStack(spacing: 6) {
                    if !model.playlists.isEmpty {
                        libraryRow("All Songs", symbol: "music.note", id: Self.allSongs)
                        libraryRow("Liked Songs", symbol: "heart.fill", id: Self.liked)
                    }
                    list
                }
                .transition(.opacity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var list: some View {
        #if os(macOS)
        KnobShiftPlaylistRows(model: model, onSpotify: onSpotify, onYouTube: onYouTube, fills: true, onOpen: open)
        #else
        ScrollView {
            VStack(spacing: 6) {
                ForEach(model.libraryPlaylists) { playlist in phoneRow(playlist) }
            }
        }
        .scrollIndicators(.never)
        #endif
    }

    private func open(_ playlist: KnobShiftPlaylist) {
        Haptics.tick()
        withAnimation(Motion.gentle) { openId = playlist.id }
    }

    /// All Songs or Liked Songs, opened in the same screen as a single playlist.
    private func libraryRow(_ title: String, symbol: String, id: String) -> some View {
        Button {
            Haptics.tick()
            withAnimation(Motion.gentle) { openId = id }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accent).frame(width: 18)
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(surface.text)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(surface.tertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(surface.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private static let allSongs = "all songs", liked = "liked songs"

    #if os(iOS)
    private func phoneRow(_ playlist: KnobShiftPlaylist) -> some View {
        let count = model.playlistCount(playlist)
        return Button { open(playlist) } label: {
            HStack(spacing: 12) {
                Image(systemName: KnobShiftPlaylistDetail.icon(playlist.kind))
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.accent).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(KnobShiftPlaylistDetail.title(playlist)).font(.system(size: 15, weight: .semibold)).foregroundStyle(surface.text).lineLimit(1)
                    Text("\(count.ready) of \(count.total) ready from \(playlist.source == .youtube ? "YouTube" : "Spotify")")
                        .font(.system(size: 12)).foregroundStyle(surface.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(surface.tertiary)
            }
            .padding(.horizontal, 12)
            .frame(height: 54)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(surface.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(KnobShiftPlaylistDetail.title(playlist)), \(count.ready) of \(count.total) songs ready")
    }
    #endif

    #if os(macOS)
    private static let emptyHint = "Your library is empty. Add songs or a Spotify or YouTube playlist from ADD MUSIC, and they wait here until you add them."
    #else
    private static let emptyHint = "Your library is empty. Sync from your Mac, and its songs and playlists wait here until you add them."
    #endif
}

/// One playlist's songs, in its own order: Play all, Add all to the queue, and a plus on each
/// song that is here; songs still on their way show where they are, and ones that could not be
/// downloaded say why. Tapping a song adds it; its menu also plays it now.
struct KnobShiftPlaylistDetail: View {
    @ObservedObject var model: KnobShiftModel
    /// nil lists every playlist's songs together, with shuffle in the header.
    let playlist: KnobShiftPlaylist?
    /// With no playlist: Liked Songs instead of All Songs.
    var liked = false
    var onBack: () -> Void
    /// Hearts redraw when a song is liked anywhere.
    @ObservedObject private var likes = KnobShiftLikes.shared
    /// The song whose YouTube matches are open, one at a time.
    @State private var pasting: String?
    @Environment(\.surface) private var surface

    #if os(iOS)
    private static let rowHeight: CGFloat = 48, nameSize: CGFloat = 14, detailSize: CGFloat = 11.5
    #else
    private static let rowHeight: CGFloat = 36, nameSize: CGFloat = 12, detailSize: CGFloat = 10
    #endif

    var body: some View {
        let songs = playlist.map(model.playlistSongs) ?? (liked ? model.likedSongs() : model.allPlaylistSongs())
        let ready = songs.filter { $0.url != nil }
        let fresh = ready.filter { !model.isQueued($0.url!) }
        let spotify = model.spotifyLikedIds
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(surface.secondary).frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Library")
                VStack(alignment: .leading, spacing: 1) {
                    Text(playlist.map(Self.title) ?? (liked ? "Liked Songs" : "All Songs")).font(.system(size: Self.nameSize + 1, weight: .semibold)).foregroundStyle(surface.text).lineLimit(1)
                    Text("\(ready.count) of \(songs.count) songs ready").font(.system(size: Self.detailSize)).foregroundStyle(surface.tertiary)
                }
                Spacer(minLength: 0)
                #if os(macOS)
                let failed = songs.filter(\.isFailed).count
                if failed > 0 {
                    Button("RETRY \(failed)") {
                        if let playlist { model.retryFailed(playlist) } else { model.retryAllFailed() }
                    }
                    .buttonStyle(.plain).font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.accent)
                    .help("Try every song that did not download again")
                }
                #endif
                if playlist == nil, !liked {
                    Button {
                        Haptics.mark()
                        Task { await model.playAllSongsQueue(ready) }
                    } label: {
                        Image(systemName: "shuffle").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.accent)
                            .frame(width: 30, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(ready.count < 2)
                    .help("Shuffle all songs in their own queue and play. Your queue stays as it is")
                    .accessibilityLabel("Shuffle all songs and play")
                }
            }
            HStack(spacing: 8) {
                // In All Songs, Play All starts the All Songs queue and leaves the user's queue alone.
                action("PLAY ALL", symbol: "play.fill", filled: true) {
                    Task { if playlist == nil, !liked { await model.playAllSongsQueue(ready, shuffled: false) } else { await model.play(ready) } }
                }
                    .disabled(ready.isEmpty)
                action(fresh.isEmpty ? "ALL IN QUEUE" : "ADD \(fresh.count) TO QUEUE", symbol: fresh.isEmpty ? "checkmark" : "plus", filled: false) {
                    Task { await model.addToQueue(fresh) }
                }
                .disabled(fresh.isEmpty)
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                        row(song, number: index + 1, spotify: spotify)
                        #if os(macOS)
                        if pasting == song.id {
                            KnobShiftSongMatches(model: model, song: song) {
                                withAnimation(Motion.gentle) { pasting = nil }
                            }
                        }
                        #endif
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    private func action(_ title: String, symbol: String, filled: Bool, perform: @escaping () -> Void) -> some View {
        Button {
            Haptics.mark()
            perform()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                Text(title).font(.system(size: 10, weight: .bold)).tracking(0.6)
            }
            .foregroundStyle(filled ? Glass.onAccent : Palette.accent)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(Capsule().fill(filled ? Palette.accent : Palette.accent.opacity(0.12)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func row(_ song: KnobShiftPlaylistSong, number: Int, spotify: Set<String>) -> some View {
        let queued = song.url.map(model.isQueued) ?? false
        let liked = likes.isLiked(song.id, spotify: spotify)
        return HStack(spacing: 10) {
            Text("\(number)").font(.system(size: Self.detailSize, weight: .medium).monospacedDigit())
                .foregroundStyle(surface.tertiary).frame(width: 22, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(song.name).font(.system(size: Self.nameSize, weight: .semibold))
                    .foregroundStyle(song.url == nil ? surface.secondary : surface.text).lineLimit(1)
                if let artist = song.artist {
                    Text(artist).font(.system(size: Self.detailSize)).foregroundStyle(surface.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if song.url != nil { heart(song, on: liked) }
            trailing(song, queued: queued)
        }
        .padding(.horizontal, 6)
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            guard song.url != nil, !queued else { return }
            Haptics.tick()
            Task { await model.addToQueue([song]) }
        }
        .contextMenu {
            if song.url != nil {
                Button { Task { await model.play([song]) } } label: { Label("Play Now", systemImage: "play.fill") }
                Button { Task { await model.playNext([song]) } } label: { Label("Play Next", systemImage: "text.insert") }
                if !queued {
                    Button { Task { await model.addToQueue([song]) } } label: { Label("Play Last", systemImage: "text.append") }
                }
                Button { model.toggleLike(song.id) } label: {
                    Label(liked ? "Unlike" : "Like", systemImage: liked ? "heart.slash" : "heart")
                }
                #if os(macOS)
                // A song added on its own has no playlist row to remove it from. Recently
                // Removed keeps it for 30 days.
                if let single = model.playlists.first(where: { $0.kind == .song && $0.spotifyOrder.contains(song.id) }) {
                    Divider()
                    Button(role: .destructive) { model.removePlaylist(single) } label: {
                        Label("Remove from Library", systemImage: "trash")
                    }
                }
                #endif
            }
        }
    }

    private func heart(_ song: KnobShiftPlaylistSong, on: Bool) -> some View {
        Button {
            Haptics.tick()
            model.toggleLike(song.id)
        } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(on ? Palette.accent : surface.tertiary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Unlike \(song.name)" : "Like \(song.name)")
    }

    @ViewBuilder private func trailing(_ song: KnobShiftPlaylistSong, queued: Bool) -> some View {
        switch song.state {
        case .ready:
            Image(systemName: queued ? "checkmark" : "plus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(queued ? surface.tertiary : Palette.accent)
                .frame(width: 28, height: 28)
                .accessibilityLabel(queued ? "In the queue" : "Add to queue")
        case .waiting(let stage):
            Text(stage).font(.system(size: Self.detailSize - 0.5)).foregroundStyle(surface.tertiary).lineLimit(1)
        case .failed(let reason):
            HStack(spacing: 8) {
                Text(reason).font(.system(size: Self.detailSize - 0.5)).foregroundStyle(Palette.accent).lineLimit(1)
                if let row = model.pending.first(where: { (playlist == nil || $0.playlistId == playlist?.id) && $0.spotifyId == song.id }) {
                    Button("RETRY") { model.retry(row) }
                        .buttonStyle(.plain).font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.accent)
                }
                #if os(macOS)
                Button {
                    withAnimation(Motion.gentle) { pasting = pasting == song.id ? nil : song.id }
                } label: {
                    Image(systemName: "link").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.accent)
                        .frame(width: 20, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Find this song on YouTube")
                .accessibilityLabel("Find \(song.name) on YouTube")
                #endif
            }
        }
    }

    /// Spotify names sometimes carry spaces around them. The Spotify import of Liked Songs is
    /// named apart from the library's own Liked Songs, which takes it in with Knob's hearts.
    static func title(_ playlist: KnobShiftPlaylist) -> String {
        playlist.kind == .liked ? "Spotify Liked Songs" : playlist.name.trimmingCharacters(in: .whitespaces)
    }

    static func icon(_ kind: KnobShiftPlaylist.Kind) -> String {
        switch kind {
        case .liked: return "heart.fill"
        case .song: return "music.note"
        case .album: return "square.stack"
        case .playlist: return "music.note.list"
        }
    }
}
