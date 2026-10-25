import SwiftUI

extension View {
    /// Long-press actions for a title: play, favorite, watched, playlists.
    func itemMenu(_ item: Item) -> some View { modifier(ItemMenu(item: item)) }
}

private struct ItemMenu: ViewModifier {
    @Environment(AppModel.self) private var model
    let item: Item
    @State private var choosingPlaylist = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                if item.isPlayable {
                    Button { model.playback.play(item) } label: { Label(item.canResume ? "Resume" : "Play", systemImage: "play.fill") }
                }
                if !item.isChannel {
                    Button {
                        Task {
                            try? await model.client?.setFavorite(item.id, !item.isFavorite)
                            await model.say(item.isFavorite ? "Removed from favorites" : "Added to favorites")
                        }
                    } label: { Label(item.isFavorite ? "Remove from favorites" : "Add to favorites", systemImage: item.isFavorite ? "heart.slash" : "heart") }
                    Button {
                        Task {
                            try? await model.client?.setPlayed(item.id, !item.isPlayed)
                            await model.say(item.isPlayed ? "Marked unwatched" : "Marked watched")
                        }
                    } label: { Label(item.isPlayed ? "Mark unwatched" : "Mark watched", systemImage: item.isPlayed ? "eye.slash" : "checkmark.circle") }
                    if ["Movie", "Series", "Season", "Episode"].contains(item.type) {
                        Button { choosingPlaylist = true } label: { Label("Add to playlist", systemImage: "text.badge.plus") }
                    }
                }
            }
            .sheet(isPresented: $choosingPlaylist) { AddToPlaylistSheet(item: item) }
    }
}
