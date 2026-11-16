import SwiftUI

@Observable
final class DetailModel {
    var item: Item
    var seasons: [Item] = []
    var seasonId: String?
    var episodes: [Item] = []
    var similar: [Item] = []
    var nextUp: Item?
    var error: String?
    var loaded = false
    var favorite: Bool
    var watched: Bool
    var sourceId: String?

    init(item: Item) {
        self.item = item
        favorite = item.isFavorite
        watched = item.isPlayed
    }

    func load(_ client: JellyfinClient) async {
        do {
            let full = try await client.item(item.id)
            item = full
            favorite = full.isFavorite
            watched = full.isPlayed
            sourceId = full.mediaSources?.first?.id
            loaded = true
        } catch {
            self.error = error.localizedDescription
            loaded = true
        }
        let id = item.id
        async let related = (try? await client.similar(id)) ?? []
        if item.type == "Series" {
            async let up = try? await client.nextUp(seriesId: id).first
            seasons = ((try? await client.seasons(id)) ?? []).filter { $0.indexNumber != nil }
            nextUp = await up
            let wanted = nextUp?.seasonId ?? seasons.first(where: { ($0.userData?.unplayedItemCount ?? 0) > 0 })?.id ?? seasons.first?.id
            await pick(season: wanted, client: client)
        } else if item.type == "Season", item.seriesId != nil {
            await pick(season: item.id, client: client)
        } else if item.isEpisode, item.seriesId != nil, let season = item.seasonId {
            seasons = []
            await pick(season: season, client: client)
        }
        similar = await related
    }

    func pick(season: String?, client: JellyfinClient) async {
        guard let season else { return }
        seasonId = season
        let seriesId = item.type == "Series" ? item.id : (item.seriesId ?? item.id)
        episodes = (try? await client.episodes(seriesId: seriesId, seasonId: season)) ?? []
    }
}

struct DetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var detail: DetailModel
    @State private var choosingPlaylist = false

    init(item: Item) { _detail = State(initialValue: DetailModel(item: item)) }

    private var item: Item { detail.item }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                hero
                VStack(alignment: .leading, spacing: 22) {
                    actions
                    if let tagline = item.taglines?.first, !tagline.isEmpty { Text(tagline).font(.subheadline.italic()).foregroundStyle(Theme.muted) }
                    if let overview = item.overview, !overview.isEmpty { Text(overview).font(.body).foregroundStyle(Theme.text.opacity(0.9)) }
                    chips
                    facts
                }
                .padding(.horizontal, 16)

                if item.type == "Series", let next = detail.nextUp {
                    Shelf(title: "Next up") { WideCard(item: next, width: 270) }
                }
                if !detail.seasons.isEmpty { seasonPicker }
                if !detail.episodes.isEmpty { episodeList }
                if let people = item.people, !people.isEmpty { cast(people) }
                if !detail.similar.isEmpty {
                    Shelf(title: "More like this") { ForEach(detail.similar) { PosterCard(item: $0) } }
                }
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .screenBackground()
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .task(id: item.id) { if let client = model.client { await detail.load(client) } }
        .sheet(isPresented: $choosingPlaylist) { AddToPlaylistSheet(item: item) }
    }

    // MARK: Hero

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            GeometryReader { proxy in
                RemoteImage(url: model.client?.backdropURL(item), name: item.seriesName ?? item.name)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            LinearGradient(stops: [.init(color: .clear, location: 0.2), .init(color: .black.opacity(0.8), location: 0.6), .init(color: .black.opacity(0.85), location: 0.88), .init(color: Theme.background, location: 1)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 8) {
                if let series = item.seriesName, item.isEpisode || item.type == "Season" {
                    if let seriesId = item.seriesId {
                        NavigationLink(value: Route.item(Item(id: seriesId, name: series, type: "Series"))) {
                            Text([series, item.seasonName].compactMap { $0 }.joined(separator: " · ")).font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                        }
                    }
                }
                if let logo = model.client?.logoURL(item) {
                    CachedImage(url: logo, contentMode: .fit)
                        .frame(maxWidth: 280, maxHeight: 90, alignment: .leading)
                } else { title }
                HStack(spacing: 8) {
                    if let rating = item.officialRating { Pill(text: rating) }
                    if let score = item.communityRating { Pill(text: "★ " + String(format: "%.1f", score)) }
                    if let critic = item.criticRating { Pill(text: "\(Int(critic))%") }
                    Text(metaLine).font(.footnote).foregroundStyle(.white.opacity(0.8))
                }
                if let genres = item.genres, !genres.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(genres.prefix(4), id: \.self) { genre in
                            NavigationLink(value: Route.genre(libraryId: nil, name: genre, types: "Movie,Series")) { Text(genre).font(.footnote).foregroundStyle(.white.opacity(0.7)) }
                            if genre != genres.prefix(4).last { Text("·").foregroundStyle(.white.opacity(0.4)) }
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 26)
        }
        .frame(height: sizeClass == .regular ? 460 : 360)
        .environment(\.colorScheme, .dark)
    }

    private var title: some View {
        Text(item.name).font(.system(size: 30, weight: .bold)).lineLimit(3).minimumScaleFactor(0.7)
    }

    private var metaLine: String {
        var parts: [String] = []
        if item.isEpisode { parts.append(item.episodeCode) }
        if let year = item.productionYear { parts.append(String(year)) }
        if item.type == "Series" { if let count = item.childCount { parts.append("\(count) Season\(count == 1 ? "" : "s")") } }
        else if item.seconds > 0 { parts.append(Format.runtime(item.seconds)) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: Actions

    private var actions: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button { model.playback.play(playTarget, mediaSourceId: detail.sourceId) } label: {
                    Label(playLabel, systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(Theme.invert, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).foregroundStyle(Theme.invertFg)
                }
                if playTarget.canResume {
                    Button { model.playback.play(playTarget, fromStart: true, mediaSourceId: detail.sourceId) } label: {
                        Text("From start").font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 14)
                            .background(Theme.surfaceStrong, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
            HStack(spacing: 10) {
                roundButton(detail.favorite ? "heart.fill" : "heart", on: detail.favorite, tint: .pink) { toggleFavorite() }
                roundButton("checkmark", on: detail.watched, tint: Theme.accent) { toggleWatched() }
                if ["Movie", "Series", "Season", "Episode"].contains(item.type) { roundButton("text.badge.plus", on: false, tint: Theme.text) { choosingPlaylist = true } }
                if let sources = item.mediaSources, sources.count > 1 {
                    Menu {
                        ForEach(sources) { source in
                            Button { detail.sourceId = source.id } label: { Label(source.name ?? "Version", systemImage: detail.sourceId == source.id ? "checkmark" : "") }
                        }
                    } label: { Text("Version").font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 44).background(Theme.surfaceStrong, in: Capsule()) }
                }
                DownloadButton(item: item)
                Spacer()
            }
        }
    }

    /// A series plays its next episode.
    private var playTarget: Item { item.type == "Series" ? (detail.nextUp ?? item) : item }

    private var playLabel: String {
        if item.type == "Series" {
            guard let next = detail.nextUp else { return "Play" }
            return "\(next.canResume ? "Resume" : "Play") \(next.episodeCode)"
        }
        return playTarget.canResume ? "Resume" : "Play"
    }

    private func roundButton(_ symbol: String, on: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(on ? tint : Theme.text)
                .frame(width: 48, height: 48).background(.ultraThinMaterial, in: Circle()).overlay(Circle().stroke(Theme.line, lineWidth: 1))
        }
    }

    private func toggleFavorite() {
        let value = !detail.favorite
        detail.favorite = value
        Task {
            do { try await model.client?.setFavorite(item.id, value) } catch { detail.favorite = !value }
        }
    }

    private func toggleWatched() {
        let value = !detail.watched
        detail.watched = value
        Task {
            do { try await model.client?.setPlayed(item.id, value) } catch { detail.watched = !value }
        }
    }

    // MARK: Body sections

    @ViewBuilder
    private var chips: some View {
        if let source = item.mediaSources?.first(where: { $0.id == detail.sourceId }) ?? item.mediaSources?.first {
            let video = source.video
            let audio = source.audioStreams.first
            let labels = [
                [resolution(video), codec(video?.codec), video?.videoRangeType.flatMap { $0 == "SDR" ? nil : $0 }].compactMap { $0 }.joined(separator: " "),
                audio.map { [codec($0.codec), channels($0.channels)].compactMap { $0 }.joined(separator: " ") } ?? "",
                source.audioStreams.count > 1 ? "\(source.audioStreams.count) audio tracks" : "",
                source.subtitleStreams.isEmpty ? "" : "\(source.subtitleStreams.count) subtitle\(source.subtitleStreams.count == 1 ? "" : "s")",
                (source.container?.split(separator: ",").first.map { $0.uppercased() }) ?? "",
            ].filter { !$0.isEmpty }
            if !labels.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) { ForEach(labels, id: \.self) { Pill(text: $0) } } }
            }
        }
    }

    @ViewBuilder
    private var facts: some View {
        let directors = (item.people ?? []).filter { $0.type == "Director" }.compactMap(\.name).prefix(3).joined(separator: ", ")
        let studios = (item.studios ?? []).compactMap(\.name).prefix(3).joined(separator: ", ")
        VStack(alignment: .leading, spacing: 8) {
            if !directors.isEmpty { fact("Director", directors) }
            if !studios.isEmpty { fact(item.type == "Series" ? "Network" : "Studio", studios) }
            if item.type == "Series", let status = item.status { fact("Status", status == "Continuing" ? "Returning series" : status) }
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.footnote).foregroundStyle(Theme.muted).frame(width: 78, alignment: .leading)
            Text(value).font(.footnote)
        }
    }

    private var seasonPicker: some View {
        Shelf(title: "Seasons") {
            ForEach(detail.seasons) { season in
                Button {
                    Task { if let client = model.client { await detail.pick(season: season.id, client: client) } }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        RemoteImage(url: model.client?.primaryURL(season, maxWidth: 360) ?? model.client?.primaryURL(item, maxWidth: 360), name: season.name)
                            .frame(width: 104, height: 156)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(detail.seasonId == season.id ? Theme.text : .clear, lineWidth: 2.5))
                        Text(season.name).font(.footnote.weight(.semibold)).lineLimit(1)
                        if let count = season.childCount { Text("\(count) episodes").font(.caption).foregroundStyle(Theme.muted) }
                    }
                    .frame(width: 104, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var episodeList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(detail.seasons.first(where: { $0.id == detail.seasonId })?.name ?? "Episodes").font(.title3.weight(.bold))
                Spacer()
                seasonDownload
            }
            .padding(.horizontal, 16)
            ForEach(detail.episodes) { episode in
                EpisodeRow(episode: episode, current: episode.id == item.id)
                    .padding(.horizontal, 16)
            }
        }
    }

    /// Downloads every episode of the season shown, a couple at a time.
    private var seasonDownload: some View {
        let downloads = DownloadManager.shared
        let playable = detail.episodes.filter { $0.isPlayable }
        let remaining = playable.filter { downloads.record(for: $0.id).map { $0.state == .failed } ?? true }
        return Menu {
            if remaining.isEmpty {
                Text("Every episode is downloaded or on its way")
            } else {
                Section("Download \(remaining.count) episode\(remaining.count == 1 ? "" : "s")") {
                    ForEach([(120, "Original quality"), (8, "High (8 Mbps)"), (4, "Medium (4 Mbps)"), (1, "Small (1 Mbps)")], id: \.0) { option in
                        Button(option.1) {
                            guard let client = model.client else { return }
                            Task { @MainActor in
                                let added = downloads.enqueue(remaining, client: client, maxBitrate: option.0 * 1_000_000, serverName: await client.serverName())
                                model.say("Downloading \(added) episode\(added == 1 ? "" : "s")")
                            }
                        }
                    }
                }
            }
        } label: {
            Label(remaining.isEmpty && !playable.isEmpty ? "Downloaded" : "Download season", systemImage: remaining.isEmpty && !playable.isEmpty ? "checkmark.circle" : "arrow.down.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(remaining.isEmpty ? Theme.muted : Theme.accent)
        }
        .disabled(playable.isEmpty)
    }

    private func cast(_ people: [Person]) -> some View {
        let shown = people.filter { $0.name != nil }
        return Shelf(title: "Cast & crew") {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, person in
                NavigationLink(value: Route.person(name: person.name ?? "", id: person.id)) {
                    VStack(spacing: 6) {
                        ZStack {
                            Circle().fill(Theme.tile(person.name ?? "?"))
                            Text(String((person.name ?? "?").prefix(1))).font(.title2.weight(.bold)).foregroundStyle(.white.opacity(0.8))
                            if let url = model.client?.personURL(person) {
                                CachedImage(url: url)
                            }
                        }
                        .frame(width: 84, height: 84).clipShape(Circle())
                        Text(person.name ?? "").font(.footnote.weight(.semibold)).lineLimit(1)
                        Text(person.role ?? (person.type == "Actor" ? "" : person.type ?? "")).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    .frame(width: 92)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Labels

    private func resolution(_ stream: MediaStream?) -> String? {
        guard let height = stream?.height else { return nil }
        switch height { case 2160...: return "4K"; case 1440...: return "1440p"; case 1080...: return "1080p"; case 720...: return "720p"; default: return "\(height)p" }
    }

    private func codec(_ name: String?) -> String? {
        guard let name else { return nil }
        let known = ["hevc": "HEVC", "h264": "H.264", "av1": "AV1", "vp9": "VP9", "eac3": "E-AC3", "ac3": "AC3", "aac": "AAC", "truehd": "TrueHD", "dts": "DTS", "flac": "FLAC", "opus": "Opus", "mp3": "MP3"]
        return known[name.lowercased()] ?? name.uppercased()
    }

    private func channels(_ count: Int?) -> String? {
        switch count { case 1: "Mono"; case 2: "Stereo"; case 6: "5.1"; case 8: "7.1"; case .some(let n): "\(n)ch"; default: nil }
    }
}

struct EpisodeRow: View {
    @Environment(AppModel.self) private var model
    let episode: Item
    var current = false
    @State private var watched: Bool?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { model.playback.play(episode) } label: {
                ZStack(alignment: .bottomLeading) {
                    RemoteImage(url: model.client?.thumbURL(episode, maxWidth: 480), name: episode.seriesName ?? episode.name)
                        .frame(width: 148, height: 83)
                    if episode.canResume { ProgressBar(value: episode.progress).padding(6) }
                    Image(systemName: "play.fill").font(.caption).padding(8).background(.black.opacity(0.45), in: Circle()).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: 148, height: 83)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            NavigationLink(value: Route.item(episode)) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(episode.indexNumber.map { "\($0). " } ?? "")\(episode.name)").font(.subheadline.weight(.semibold)).lineLimit(2).foregroundStyle(current ? Theme.accent : Theme.text)
                    Text([Format.runtime(episode.seconds), episode.premiereDate.flatMap(JellyDate.parse).map { Format.day($0) } ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.muted)
                    if let overview = episode.overview { Text(overview).font(.caption).foregroundStyle(Theme.textSoft).lineLimit(2) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            Button {
                let value = !(watched ?? episode.isPlayed)
                watched = value
                Task { do { try await model.client?.setPlayed(episode.id, value) } catch { watched = !value } }
            } label: {
                Image(systemName: "checkmark.circle" + ((watched ?? episode.isPlayed) ? ".fill" : "")).font(.title3)
                    .foregroundStyle((watched ?? episode.isPlayed) ? Theme.accent : Theme.muted)
            }
            .buttonStyle(.plain)
        }
    }
}
