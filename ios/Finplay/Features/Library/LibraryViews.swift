import SwiftUI

@Observable
final class BrowseModel {
    var base: JellyfinClient.ItemQuery
    var items: [Item] = []
    var total = 0
    var loading = false
    var error: String?
    private var generation = 0

    init(base: JellyfinClient.ItemQuery) { self.base = base }

    func reload(_ client: JellyfinClient) async {
        generation += 1
        items = []
        total = 0
        loading = false
        await loadMore(client)
    }

    func loadMore(_ client: JellyfinClient) async {
        guard !loading, items.isEmpty || items.count < total else { return }
        loading = true
        let mine = generation
        defer { if mine == generation { loading = false } }
        var query = base
        query.start = items.count
        query.limit = 60
        do {
            let page = try await client.items(query)
            guard mine == generation else { return }
            items += page.items.filter { new in !items.contains { $0.id == new.id } }
            total = page.totalRecordCount ?? items.count
            error = nil
        } catch { if mine == generation { self.error = error.localizedDescription } }
    }
}

/// A sortable, filterable grid of posters that pages in as you scroll.
struct BrowseGrid: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var browse: BrowseModel
    let title: String
    var genres: [String] = []
    var showsFilters = true
    private let original: JellyfinClient.ItemQuery
    @State private var sort = "SortName"
    @State private var descending = false
    @State private var unwatched = false
    @State private var favorites = false
    @State private var genre: String?

    init(title: String, base: JellyfinClient.ItemQuery, genres: [String] = [], showsFilters: Bool = true) {
        self.title = title
        self.genres = genres
        self.showsFilters = showsFilters
        self.original = base
        _sort = State(initialValue: base.sortBy ?? "SortName")
        _browse = State(initialValue: BrowseModel(base: base))
    }

    private var posterWidth: CGFloat { sizeClass == .regular ? 150 : 108 }
    private var columns: [GridItem] { [GridItem(.adaptive(minimum: posterWidth), spacing: 12, alignment: .top)] }
    private let sorts: [(String, String)] = [("SortName", "Name"), ("DateCreated", "Date added"), ("PremiereDate", "Release date"), ("CommunityRating", "Rating"), ("Random", "Random")]
    private var signature: String { "\(sort)|\(descending)|\(unwatched)|\(favorites)|\(genre ?? "")" }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(browse.items) { item in
                    PosterCard(item: item, width: posterWidth)
                        .onAppear {
                            if item.id == browse.items.last?.id, let client = model.client { Task { await browse.loadMore(client) } }
                        }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8)
            if browse.loading { ProgressView().padding(24) }
            if let error = browse.error, browse.items.isEmpty { ErrorNote(message: error) { reload() } }
            if browse.items.isEmpty && !browse.loading && browse.error == nil { Text("Nothing here.").foregroundStyle(Theme.muted).padding(40) }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .toolbar { if showsFilters { ToolbarItem(placement: .topBarTrailing) { filterMenu } } }
        .screenBackground()
        .task(id: signature) { reload() }
    }

    private func reload() {
        guard let client = model.client else { return }
        var query = original
        query.sortBy = sort
        query.sortOrder = sort == "Random" ? nil : (descending ? (sort == "SortName" ? "Descending" : "Ascending") : (sort == "SortName" ? "Ascending" : "Descending"))
        var filters: [String] = original.filters.map { [$0] } ?? []
        if unwatched { filters.append("IsUnplayed") }
        if favorites { filters.append("IsFavorite") }
        query.filters = filters.isEmpty ? nil : filters.joined(separator: ",")
        if let genre { query.genres = genre }
        browse.base = query
        Task { await browse.reload(client) }
    }

    private var filterMenu: some View {
        Menu {
            Picker("Sort by", selection: $sort) { ForEach(sorts, id: \.0) { Text($0.1).tag($0.0) } }
            Toggle("Reverse order", isOn: $descending)
            Section("Show") {
                Toggle("Unwatched only", isOn: $unwatched)
                Toggle("Favorites only", isOn: $favorites)
            }
            if !genres.isEmpty {
                Picker("Genre", selection: $genre) {
                    Text("All genres").tag(String?.none)
                    ForEach(genres, id: \.self) { Text($0).tag(String?.some($0)) }
                }
            }
        } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
    }
}

struct LibraryListView: View {
    @Environment(AppModel.self) private var model
    @State private var libraries: [Item] = []
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 14)], spacing: 14) {
                ForEach(libraries.filter { $0.collectionType != "livetv" }) { library in
                    NavigationLink(value: Route.library(library)) {
                        ZStack(alignment: .bottomLeading) {
                            Rectangle().fill(Theme.tile(library.name))
                            LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                            VStack(alignment: .leading, spacing: 4) {
                                Image(systemName: symbol(library)).font(.title2)
                                Text(library.name).font(.headline)
                            }
                            .padding(14)
                        }
                        .frame(height: 110)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            if let error { ErrorNote(message: error) { Task { await load() } } }
            if !loaded { ProgressView().padding(40) }
        }
        .navigationTitle("Library")
        .screenBackground()
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let client = model.client else { return }
        do { libraries = try await client.views(); error = nil } catch { self.error = error.localizedDescription }
        loaded = true
    }

    private func symbol(_ library: Item) -> String {
        switch library.collectionType {
        case "movies": "film.fill"
        case "tvshows": "tv.fill"
        case "music": "music.note"
        case "boxsets": "square.stack.fill"
        case "playlists": "music.note.list"
        default: "folder.fill"
        }
    }
}

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    let library: Item
    @State private var genres: [String] = []

    private var types: String {
        switch library.collectionType {
        case "movies": "Movie"
        case "tvshows": "Series"
        case "boxsets": "BoxSet"
        case "music": "MusicAlbum"
        default: "Movie,Series,BoxSet"
        }
    }

    var body: some View {
        BrowseGrid(title: library.name, base: .init(parentId: library.id, types: types, sortBy: "SortName"), genres: genres)
            .task {
                if let client = model.client { genres = ((try? await client.genres(parentId: library.id, types: types)) ?? []).map(\.name) }
            }
    }
}

struct GenreView: View {
    let libraryId: String?
    let name: String
    let types: String

    var body: some View {
        BrowseGrid(title: name, base: .init(parentId: libraryId, types: types, sortBy: "Random", genres: name))
    }
}

struct PersonView: View {
    let name: String
    let id: String?

    var body: some View {
        BrowseGrid(title: name, base: .init(types: "Movie,Series", sortBy: "PremiereDate", sortOrder: "Descending", extra: id.map { ["PersonIds": $0] } ?? [:]), showsFilters: false)
    }
}
