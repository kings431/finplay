import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var term = ""
    @State private var movies: [Item] = []
    @State private var shows: [Item] = []
    @State private var episodes: [Item] = []
    @State private var other: [Item] = []
    @State private var searching = false
    @State private var failure: String?
    @State private var recent: [String] = UserDefaults.standard.stringArray(forKey: "recentSearches") ?? []
    @State private var suggestedMovies: [Item] = []
    @State private var suggestedShows: [Item] = []

    private var idle: Bool { term.trimmingCharacters(in: .whitespaces).count < 2 }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if idle { idleContent } else { resultContent }
            }
            .padding(.vertical, 12)
        }
        .navigationTitle("Search")
        .searchable(text: $term, placement: .navigationBarDrawer(displayMode: .always), prompt: "Movies, shows and episodes")
        .onSubmit(of: .search) { remember(term) }
        .screenBackground()
        .task(id: term) { await search() }
        .task { await loadSuggestions() }
    }

    @ViewBuilder
    private var idleContent: some View {
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Recent searches").font(.title3.weight(.bold))
                    Spacer()
                    Button("Clear") { recent = []; UserDefaults.standard.removeObject(forKey: "recentSearches") }.font(.footnote)
                }
                FlowChips(items: recent) { term = $0 }
            }
            .padding(.horizontal, 16)
        }
        if !suggestedMovies.isEmpty { Shelf(title: "Movies to try", subtitle: "Highly rated movies you haven't seen") { ForEach(suggestedMovies) { PosterCard(item: $0) } } }
        if !suggestedShows.isEmpty { Shelf(title: "Shows to try", subtitle: "Highly rated series you haven't finished") { ForEach(suggestedShows) { PosterCard(item: $0) } } }
    }

    @ViewBuilder
    private var resultContent: some View {
        if let failure { ErrorNote(message: failure) }
        if searching && movies.isEmpty && shows.isEmpty && episodes.isEmpty && other.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
        if !searching && failure == nil && movies.isEmpty && shows.isEmpty && episodes.isEmpty && other.isEmpty {
            Text("No matches.").foregroundStyle(Theme.muted).frame(maxWidth: .infinity).padding(.top, 40)
        }
        if !movies.isEmpty { Shelf(title: "Movies") { ForEach(movies) { PosterCard(item: $0) } } }
        if !shows.isEmpty { Shelf(title: "Shows") { ForEach(shows) { PosterCard(item: $0) } } }
        if !episodes.isEmpty { Shelf(title: "Episodes") { ForEach(episodes) { WideCard(item: $0) } } }
        if !other.isEmpty { Shelf(title: "Collections & music") { ForEach(other) { PosterCard(item: $0) } } }
    }

    private func remember(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard query.count >= 2 else { return }
        recent = Array(([query] + recent.filter { $0.lowercased() != query.lowercased() }).prefix(8))
        UserDefaults.standard.set(recent, forKey: "recentSearches")
    }

    private func search() async {
        let query = term.trimmingCharacters(in: .whitespaces)
        guard query.count >= 2, let client = model.client else {
            movies = []; shows = []; episodes = []; other = []; searching = false
            return
        }
        searching = true
        try? await Task.sleep(for: .milliseconds(280))
        if Task.isCancelled { return }
        func find(_ types: String, _ limit: Int = 24) async throws -> [Item] {
            try await client.items(.init(types: types, limit: limit, search: query, extra: ["EnableTotalRecordCount": "false"])).items
        }
        do {
            async let a = find("Movie"), b = find("Series"), c = find("Episode", 30), d = find("BoxSet,MusicAlbum,Audio", 18)
            let (m, s, e, o) = try await (a, b, c, d)
            if Task.isCancelled { return }
            movies = m; shows = s; episodes = e; other = o
            failure = nil
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
        if !Task.isCancelled { searching = false }
    }

    private func loadSuggestions() async {
        guard let client = model.client, suggestedMovies.isEmpty else { return }
        func pick(_ types: String) async -> [Item] {
            (try? await client.items(.init(types: types, sortBy: "Random", limit: 18, filters: "IsUnplayed", extra: ["MinCommunityRating": "6.5", "EnableTotalRecordCount": "false"])).items) ?? []
        }
        async let m = pick("Movie"), s = pick("Series")
        suggestedMovies = await m
        suggestedShows = await s
    }
}

/// Chips that wrap onto as many lines as they need.
struct FlowChips: View {
    let items: [String]
    let pick: (String) -> Void

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(items, id: \.self) { text in
                Button { pick(text) } label: { Text(text).font(.subheadline).padding(.horizontal, 12).padding(.vertical, 7).background(Theme.surfaceStrong, in: Capsule()) }
                    .buttonStyle(.plain)
            }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? 320, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.map { $0.width }.max() ?? 0, height: rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if rows[rows.count - 1].width + size.width > width, !rows[rows.count - 1].indices.isEmpty { rows.append(Row()) }
            rows[rows.count - 1].indices.append(index)
            rows[rows.count - 1].width += size.width + (rows[rows.count - 1].indices.count > 1 ? spacing : 0)
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}
