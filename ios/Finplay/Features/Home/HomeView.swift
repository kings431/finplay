import SwiftUI

struct HomeRow: Identifiable {
    enum Kind { case poster, wide, rank }
    let id: String
    var title: String
    var subtitle: String?
    var kind: Kind = .poster
    var items: [Item]
    var action: Route?
    var minimum = 5
}

@Observable
final class HomeModel {
    var hero: [(item: Item, label: String)] = []
    var rows: [HomeRow] = []
    var error: String?
    var loaded = false
    private var loading = false

    private static let browse = "Movie,Series"

    func load(client: JellyfinClient, force: Bool = false) async {
        guard !loading, force || !loaded else { return }
        loading = true
        defer { loading = false }
        error = nil
        do {
            async let resumeResult = client.resume()
            async let nextResult = client.nextUp()
            async let moviesResult = client.latest(types: "Movie")
            async let showsResult = client.latest(types: "Series")
            let (resume, nextUp, movies, shows) = try await (resumeResult, nextResult, moviesResult, showsResult)

            var base: [HomeRow] = []
            if !resume.isEmpty { base.append(HomeRow(id: "resume", title: "Continue watching", kind: .poster, items: resume, minimum: 1)) }
            if !nextUp.isEmpty { base.append(HomeRow(id: "next", title: "Next up", kind: .poster, items: nextUp, minimum: 1)) }
            if !movies.isEmpty { base.append(HomeRow(id: "movies", title: "Recently added movies", items: movies)) }
            if !shows.isEmpty { base.append(HomeRow(id: "shows", title: "Recently added shows", items: shows)) }
            rows = base
            loaded = true

            let picks = (try? await client.items(.init(types: Self.browse, sortBy: "Random", limit: 16, slim: false, extra: ["MinCommunityRating": "7", "EnableTotalRecordCount": "false"])).items) ?? []
            var heroes: [(Item, String)] = []
            for item in resume.prefix(2) { heroes.append((item, "Continue watching")) }
            if let next = nextUp.first(where: { next in !heroes.contains { $0.0.id == next.id } }) { heroes.append((next, "Next up")) }
            for pick in picks where pick.backdropImageTags?.isEmpty == false || pick.imageTag("Primary") != nil {
                if heroes.count >= 6 { break }
                if !heroes.contains(where: { $0.0.id == pick.id }) { heroes.append((pick, "Picked for you")) }
            }
            hero = heroes.map { (item: $0.0, label: $0.1) }

            let discovery = await discoveryRows(client)
            rows = base + discovery
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Discovery

    private func query(_ client: JellyfinClient, _ q: JellyfinClient.ItemQuery) async -> [Item] {
        (try? await client.items(q).items) ?? []
    }

    private func discoveryRows(_ client: JellyfinClient) async -> [HomeRow] {
        let noCount = ["EnableTotalRecordCount": "false"]
        let recent = ISO8601DateFormatter().string(from: Calendar.current.date(byAdding: .year, value: -2, to: Date()) ?? Date())
        async let top = topRow(client)
        async let unseen = query(client, .init(types: "Movie", sortBy: "Random", limit: 24, filters: "IsUnplayed", extra: noCount))
        async let fresh = query(client, .init(types: Self.browse, sortBy: "PremiereDate", sortOrder: "Descending", limit: 24, extra: noCount.merging(["MinPremiereDate": recent]) { $1 }))
        async let binge = query(client, .init(types: "Series", sortBy: "Random", limit: 24, filters: "IsUnplayed", extra: noCount.merging(["MinCommunityRating": "7.5"]) { $1 }))
        async let acclaimed = query(client, .init(types: "Movie", sortBy: "Random", limit: 24, extra: noCount.merging(["MinCriticRating": "85"]) { $1 }))
        async let favorites = query(client, .init(types: Self.browse, sortBy: "Random", limit: 24, filters: "IsFavorite", extra: noCount))
        async let genreNames = (try? await client.genres(parentId: nil, types: Self.browse)) ?? []
        let genres = Array((await genreNames).map(\.name).shuffled().prefix(4))
        var genreRows: [HomeRow] = []
        for name in genres {
            let items = await query(client, .init(types: Self.browse, sortBy: "Random", limit: 24, genres: name, extra: noCount))
            genreRows.append(HomeRow(id: "genre-\(name)", title: name, items: items, action: .genre(libraryId: nil, name: name, types: Self.browse)))
        }
        var rows: [HomeRow?] = [await top]
        rows.append(HomeRow(id: "unseen", title: "Picked for you", subtitle: "Movies you haven't seen yet", items: await unseen))
        rows.append(genreRows.first)
        rows.append(HomeRow(id: "fresh", title: "New releases", subtitle: "Out in the last two years", items: await fresh))
        rows.append(genreRows.dropFirst().first)
        rows.append(HomeRow(id: "binge", title: "Binge-worthy shows", subtitle: "Highly rated series you haven't finished", items: await binge))
        rows.append(genreRows.dropFirst(2).first)
        rows.append(HomeRow(id: "acclaimed", title: "Critically acclaimed", items: await acclaimed))
        rows.append(genreRows.dropFirst(3).first)
        rows.append(HomeRow(id: "favorites", title: "Your favorites", items: await favorites, minimum: 1))
        return rows.compactMap { $0 }.filter { $0.items.count >= $0.minimum }
    }

    /// The Top 10: the best-rated titles you haven't seen, through a different lens each day
    /// (everything, movies, shows, a genre, a decade).
    private func topRow(_ client: JellyfinClient) async -> HomeRow? {
        let name = await client.serverName()
        let where_ = name.isEmpty ? "on your server" : "on \(name)"
        let genres = ((try? await client.genres(parentId: nil, types: Self.browse)) ?? []).map(\.name).sorted()
        let day = Int(Date().timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT())) / 86_400
        let decades = [1970, 1980, 1990, 2000, 2010]

        func lens(_ day: Int) -> (title: String, query: JellyfinClient.ItemQuery) {
            var q = JellyfinClient.ItemQuery(types: Self.browse, sortBy: "CommunityRating,SortName", sortOrder: "Descending", limit: 10, filters: "IsUnplayed", extra: ["MinCommunityRating": "1", "EnableTotalRecordCount": "false"])
            let cycle = day / 5
            switch day % 5 {
            case 1: q.types = "Movie"; return ("Top 10 Movies \(where_)", q)
            case 2: q.types = "Series"; return ("Top 10 Shows \(where_)", q)
            case 3 where !genres.isEmpty: let genre = genres[cycle % genres.count]; q.genres = genre; return ("Top 10 \(genre) \(where_)", q)
            case 4: let decade = decades[cycle % decades.count]; q.years = (0..<10).map { String(decade + $0) }.joined(separator: ","); return ("Top 10 of the \(decade)s \(where_)", q)
            default: return ("Top 10 \(where_)", q)
            }
        }

        var chosen = lens(day)
        var items = await query(client, chosen.query)
        if items.count < 5 { chosen = lens(0); items = await query(client, chosen.query) }
        guard items.count >= 5 else { return nil }
        return HomeRow(id: "top", title: chosen.title, subtitle: "Highest rated you haven't seen", kind: .rank, items: items)
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var home = HomeModel()
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ScrollViewReader { scroller in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                Color.clear.frame(height: 0).id("top")
                // The hero's space is held from the first frame, so rows arriving never shove the page.
                if !home.hero.isEmpty { HeroCarousel(entries: home.hero) }
                else if home.error == nil { ProgressView().frame(maxWidth: .infinity).frame(height: sizeClass == .regular ? 560 : 470) }
                if let error = home.error, home.rows.isEmpty {
                    ErrorNote(message: error) { Task { await reload() } }
                }
                ForEach(home.rows) { row in rowView(row) }
            }
            .padding(.bottom, 30)
        }
        .ignoresSafeArea(edges: .top)
        .screenBackground()
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await reload(force: true) }
        .task(id: model.accounts.current?.id) { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: .scrollToTop)) { _ in withAnimation { scroller.scrollTo("top", anchor: .top) } }
        }
    }

    private func reload(force: Bool = false) async {
        guard let client = model.client else { return }
        await home.load(client: client, force: force)
    }

    @ViewBuilder
    private func rowView(_ row: HomeRow) -> some View {
        Shelf(title: row.title, subtitle: row.subtitle, action: row.action) {
            switch row.kind {
            case .poster: ForEach(row.items) { PosterCard(item: $0) }
            case .wide: ForEach(row.items) { WideCard(item: $0) }
            case .rank: ForEach(Array(row.items.enumerated()), id: \.element.id) { RankCard(item: $1, rank: $0 + 1) }
            }
        }
    }
}

private struct HeroCarousel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    let entries: [(item: Item, label: String)]
    @State private var index = 0
    private let timer = Timer.publish(every: 7, on: .main, in: .common).autoconnect()

    var body: some View {
        let height: CGFloat = sizeClass == .regular ? 560 : 470
        ZStack(alignment: .bottom) {
            // Slides are stacked and cross-faded, with every backdrop loaded up front, so changing
            // slide never waits on the network or reloads a picture.
            ZStack {
                ForEach(Array(entries.enumerated()), id: \.offset) { offset, entry in
                    HeroSlide(item: entry.item, label: entry.label)
                        .opacity(offset == index ? 1 : 0)
                        .allowsHitTesting(offset == index)
                        .zIndex(offset == index ? 1 : 0)
                }
            }
            .animation(.easeInOut(duration: 0.7), value: index)
            .gesture(DragGesture(minimumDistance: 24).onEnded { value in
                guard entries.count > 1, abs(value.translation.width) > abs(value.translation.height) else { return }
                step(value.translation.width < 0 ? 1 : -1)
            })
            HStack(spacing: 6) {
                ForEach(0..<entries.count, id: \.self) { dot in
                    Capsule().fill(dot == index ? Color.white : Color.white.opacity(0.35)).frame(width: dot == index ? 18 : 6, height: 6)
                }
            }
            .padding(.bottom, 10)
            .animation(.easeOut(duration: 0.2), value: index)
        }
        .frame(height: height)
        .onReceive(timer) { _ in step(1) }
        .task(id: entries.count) {
            ImageStore.shared.prefetch(entries.flatMap { [model.client?.backdropURL($0.item), model.client?.logoURL($0.item)] })
        }
    }

    private func step(_ direction: Int) {
        guard entries.count > 1 else { return }
        index = (index + direction + entries.count) % entries.count
    }
}

private struct HeroSlide: View {
    @Environment(AppModel.self) private var model
    let item: Item
    let label: String

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            GeometryReader { proxy in
                RemoteImage(url: model.client?.backdropURL(item), name: item.seriesName ?? item.name)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.72), Theme.background], startPoint: .center, endPoint: .bottom)
            LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .center)
            VStack(alignment: .leading, spacing: 10) {
                Text(label.uppercased()).font(.caption.weight(.bold)).kerning(1.2).foregroundStyle(.white.opacity(0.75))
                if let logo = model.client?.logoURL(item) {
                    CachedImage(url: logo, contentMode: .fit)
                        .frame(maxWidth: 260, maxHeight: 80, alignment: .leading)
                } else { title }
                if let line = meta { Text(line).font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.85)) }
                if let overview = item.overview, !overview.isEmpty {
                    Text(overview).font(.footnote).foregroundStyle(.white.opacity(0.75)).lineLimit(2)
                }
                HStack(spacing: 10) {
                    Button { model.playback.play(item) } label: {
                        Label(item.canResume ? "Resume" : "Play", systemImage: "play.fill").font(.headline).padding(.horizontal, 22).padding(.vertical, 11)
                            .background(.white, in: Capsule()).foregroundStyle(.black)
                    }
                    NavigationLink(value: Route.item(item)) {
                        Label("Info", systemImage: "info.circle").font(.headline).padding(.horizontal, 18).padding(.vertical, 11)
                            .background(.ultraThinMaterial, in: Capsule()).overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 1)).foregroundStyle(.white)
                    }
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20).padding(.bottom, 34)
            .environment(\.colorScheme, .dark)
        }
    }

    private var title: some View {
        Text(item.seriesName ?? item.name).font(.system(size: 32, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
    }

    private var meta: String? {
        var parts: [String] = []
        if item.isEpisode { parts.append(item.episodeCode); parts.append(item.name) }
        if let year = item.productionYear { parts.append(String(year)) }
        if let rating = item.officialRating { parts.append(rating) }
        if item.seconds > 0 { parts.append(Format.runtime(item.seconds)) }
        let line = parts.filter { !$0.isEmpty }.joined(separator: "  ·  ")
        return line.isEmpty ? nil : line
    }
}
