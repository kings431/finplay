import SwiftUI

@Observable
final class LiveTVModel {
    var channels: [Item] = []
    var error: String?
    var loaded = false
    private var loading = false

    func load(_ client: JellyfinClient, force: Bool = false) async {
        guard !loading, force || !loaded else { return }
        loading = true
        defer { loading = false }
        do {
            channels = try await client.liveChannels()
            error = nil
        } catch { self.error = error.localizedDescription }
        loaded = true
    }
}

enum LiveTab: String, CaseIterable, Identifiable {
    case guide = "Guide", now = "On now", hockey = "Hockey"
    var id: String { rawValue }
}

struct LiveTVView: View {
    @Environment(AppModel.self) private var model
    @State private var live = LiveTVModel()
    @State private var tab: LiveTab = .guide

    var body: some View {
        VStack(spacing: 0) {
            Picker("View", selection: $tab) { ForEach(LiveTab.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16).padding(.vertical, 8)
            Group {
                if let error = live.error, live.channels.isEmpty {
                    ErrorNote(message: error) { reload(force: true) }
                } else if live.loaded && live.channels.isEmpty {
                    ErrorNote(message: "No channels yet. An admin can add a tuner and guide data in the Jellyfin dashboard under Live TV.")
                } else if !live.loaded {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    switch tab {
                    case .guide: GuideView(channels: live.channels)
                    case .now: OnNowView(channels: live.channels)
                    case .hockey: HockeyView(channels: live.channels)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Live TV")
        .navigationBarTitleDisplayMode(.inline)
        .screenBackground()
        .task { reload() }
        .refreshable { await refresh() }
    }

    private func reload(force: Bool = false) {
        Task { await refresh(force: force) }
    }

    private func refresh(force: Bool = false) async {
        guard let client = model.client else { return }
        await live.load(client, force: force)
    }
}

// MARK: - On now

private enum Category: String, CaseIterable, Identifiable {
    case all = "All", movies = "Movies", series = "Shows", sports = "Sports", news = "News", kids = "Kids"
    var id: String { rawValue }

    func matches(_ program: Program?) -> Bool {
        switch self {
        case .all: true
        case .movies: program?.isMovie == true
        case .series: program?.isSeries == true
        case .sports: program?.isSports == true
        case .news: program?.isNews == true
        case .kids: program?.isKids == true
        }
    }
}

/// Where a channel's current programme is shown on "On now", first match wins.
private let groups: [(label: String, category: Category?)] = [("Sports", .sports), ("News", .news), ("Kids", .kids), ("Movies", .movies), ("Shows", .series), ("Everything else", nil)]

struct OnNowView: View {
    let channels: [Item]
    @State private var category: Category = .all

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18, pinnedViews: []) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Category.allCases) { entry in
                            let count = channels.filter { entry.matches($0.currentProgram) }.count
                            Button { category = entry } label: {
                                HStack(spacing: 6) {
                                    Text(entry.rawValue)
                                    Text("\(count)").font(.caption).opacity(0.6)
                                }
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 13).padding(.vertical, 7)
                                .background(category == entry ? Theme.invert : Theme.surfaceStrong, in: Capsule())
                                .foregroundStyle(category == entry ? Theme.invertFg : Theme.text)
                            }
                            .disabled(entry != .all && count == 0)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    content(now: context.date)
                }
            }
            .padding(.bottom, 24)
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        let shown = channels.filter { category.matches($0.currentProgram) }
        if shown.isEmpty {
            Text("Nothing in this category is on right now.").foregroundStyle(Theme.muted).frame(maxWidth: .infinity).padding(.top, 40)
        } else if category != .all {
            tiles(shown, now: now)
        } else {
            let sections = sectioned(shown)
            ForEach(sections, id: \.label) { section in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(section.label).font(.title3.weight(.bold))
                        Text("\(section.channels.count)").font(.footnote).foregroundStyle(Theme.muted)
                    }
                    .padding(.horizontal, 16)
                    tiles(section.label == "Sports" ? section.channels.sorted { ($0.currentProgram?.name ?? "") < ($1.currentProgram?.name ?? "") } : section.channels, now: now)
                }
            }
        }
    }

    private func sectioned(_ shown: [Item]) -> [(label: String, channels: [Item])] {
        var buckets = Array(repeating: [Item](), count: groups.count)
        for channel in shown {
            let index = groups.firstIndex { $0.category?.matches(channel.currentProgram) ?? true } ?? groups.count - 1
            buckets[index].append(channel)
        }
        return zip(groups, buckets).filter { !$0.1.isEmpty }.map { (label: $0.0.label, channels: $0.1) }
    }

    private func tiles(_ list: [Item], now: Date) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 10)], spacing: 10) {
            ForEach(list) { ChannelTile(channel: $0, now: now) }
        }
        .padding(.horizontal, 16)
    }
}

struct ChannelLogo: View {
    @Environment(AppModel.self) private var model
    let channel: Item
    var size: CGFloat = 52

    var body: some View {
        ZStack {
            Theme.tile(channel.name)
            Text(channel.channelNumber ?? String(channel.name.prefix(3))).font(.footnote.weight(.bold)).foregroundStyle(Theme.text.opacity(0.85))
            if let url = model.client?.primaryURL(channel, maxWidth: 200) {
                AsyncImage(url: url) { $0.resizable().scaledToFit().padding(6) } placeholder: { Color.clear }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

struct ChannelTile: View {
    @Environment(AppModel.self) private var model
    let channel: Item
    let now: Date

    var body: some View {
        let program = channel.currentProgram
        Button { model.playback.play(channel) } label: {
            HStack(spacing: 12) {
                ChannelLogo(channel: channel)
                VStack(alignment: .leading, spacing: 3) {
                    Text(program?.name ?? channel.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text([[channel.channelNumber, channel.name].compactMap { $0 }.joined(separator: " "), program.map { "\(Format.time($0.startDate)) – \(Format.time($0.endDate))" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    if let program {
                        HStack(spacing: 8) {
                            ProgressBar(value: program.progress(at: now))
                            Text(program.timeLeft(at: now)).font(.caption2).foregroundStyle(Theme.muted).monospacedDigit().fixedSize()
                        }
                        .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}
