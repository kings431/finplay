import SwiftUI

struct PlaylistsView: View {
    @Environment(AppModel.self) private var model
    @State private var playlists: [Item] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        List {
            ForEach(playlists) { playlist in
                NavigationLink(value: Route.playlist(playlist)) {
                    HStack(spacing: 12) {
                        RemoteImage(url: model.client?.primaryURL(playlist, maxWidth: 200), name: playlist.name)
                            .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(playlist.name).font(.headline)
                            Text("\(playlist.childCount ?? 0) titles").font(.footnote).foregroundStyle(Theme.muted)
                        }
                    }
                }
                .listRowBackground(RowBackground())
            }
            if loaded && playlists.isEmpty { Text("No playlists yet. Add a title to one from its page or by long-pressing it.").font(.footnote).foregroundStyle(Theme.muted).listRowBackground(Color.clear) }
        }
        .scrollContentBackground(.hidden).listRowBackground(RowBackground())
        .navigationTitle("Playlists")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { naming = true } label: { Image(systemName: "plus") } } }
        .alert("New playlist", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Create") { create() }
            Button("Cancel", role: .cancel) { name = "" }
        }
        .screenBackground()
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let client = model.client else { return }
        do { playlists = try await client.playlists(); error = nil } catch { self.error = error.localizedDescription }
        loaded = true
    }

    private func create() {
        let title = name.trimmingCharacters(in: .whitespaces)
        name = ""
        guard !title.isEmpty, let client = model.client else { return }
        Task { try? await client.createPlaylist(name: title, ids: []); await load() }
    }
}

struct PlaylistView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let playlist: Item
    @State private var items: [Item] = []
    @State private var loaded = false
    @State private var confirmDelete = false

    var body: some View {
        List {
            if let first = items.first {
                Button { model.playback.play(first) } label: { Label("Play all", systemImage: "play.fill").font(.headline) }
                    .listRowBackground(Theme.accent.opacity(0.25))
            }
            ForEach(items, id: \.listIdentity) { item in
                HStack(spacing: 12) {
                    Button { model.playback.play(item) } label: {
                        RemoteImage(url: model.client?.thumbURL(item, maxWidth: 360), name: item.seriesName ?? item.name).frame(width: 110, height: 62)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    NavigationLink(value: Route.item(item)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                            Text([item.seriesName, item.episodeCode, Format.runtime(item.seconds)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                }
                .listRowBackground(RowBackground())
                .swipeActions {
                    Button(role: .destructive) { remove(item) } label: { Label("Remove", systemImage: "trash") }
                }
            }
            if loaded && items.isEmpty { Text("This playlist is empty.").font(.footnote).foregroundStyle(Theme.muted).listRowBackground(Color.clear) }
        }
        .scrollContentBackground(.hidden).listRowBackground(RowBackground())
        .navigationTitle(playlist.name)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") } } }
        .confirmationDialog("Delete this playlist?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete playlist", role: .destructive) { Task { try? await model.client?.deletePlaylist(playlist.id); dismiss() } }
        }
        .screenBackground()
        .task { await load() }
    }

    private func load() async {
        guard let client = model.client else { return }
        items = (try? await client.playlistItems(playlist.id)) ?? []
        loaded = true
    }

    private func remove(_ item: Item) {
        guard let entry = item.playlistItemId, let client = model.client else { return }
        items.removeAll { $0.playlistItemId == entry }
        Task { try? await client.removeFromPlaylist(playlist.id, entryIds: [entry]) }
    }
}

extension Item {
    /// Playlists can hold a title twice, so rows are told apart by their entry id.
    var listIdentity: String { playlistItemId ?? id }
}

struct AddToPlaylistSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: Item
    @State private var playlists: [Item] = []
    @State private var loaded = false
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Button { naming = true } label: { Label("New playlist", systemImage: "plus") }
                ForEach(playlists) { playlist in
                    Button { add(to: playlist) } label: {
                        HStack { Text(playlist.name); Spacer(); Text("\(playlist.childCount ?? 0)").foregroundStyle(Theme.muted) }
                    }
                }
                if loaded && playlists.isEmpty { Text("No playlists yet.").foregroundStyle(Theme.muted) }
            }
            .navigationTitle("Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("New playlist", isPresented: $naming) {
                TextField("Name", text: $name)
                Button("Create") { create() }
                Button("Cancel", role: .cancel) { name = "" }
            }
            .task { await load() }
        }
        .presentationDetents([.medium, .large])
    }

    private func load() async {
        guard let client = model.client else { return }
        playlists = (try? await client.playlists()) ?? []
        loaded = true
    }

    private func add(to playlist: Item) {
        guard let client = model.client else { return }
        Task {
            do { try await client.addToPlaylist(playlist.id, ids: [item.id]); await model.say("Added to \(playlist.name)") } catch { await model.say("Couldn't add that.") }
            dismiss()
        }
    }

    private func create() {
        let title = name.trimmingCharacters(in: .whitespaces)
        name = ""
        guard !title.isEmpty, let client = model.client else { return }
        Task {
            do { try await client.createPlaylist(name: title, ids: [item.id]); await model.say("Created \(title)") } catch { await model.say("Couldn't create that.") }
            dismiss()
        }
    }
}
