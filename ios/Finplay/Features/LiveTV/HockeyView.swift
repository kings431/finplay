import SwiftUI

@Observable
final class HockeyModel {
    var weeks: [String: [NhlGame]] = [:]
    var error: String?
    var loading = false

    func load(days: [Date]) async {
        guard let first = days.first, let last = days.last else { return }
        loading = true
        defer { loading = false }
        let calendar = Calendar.current
        // The API files games under US Eastern days, so a local day can start in the one before.
        let keys = [Sports.dayKey(calendar.date(byAdding: .day, value: -1, to: first) ?? first), Sports.dayKey(last)]
        for key in keys where weeks[key] == nil {
            do { weeks[key] = try await Sports.schedule(from: key); error = nil } catch { self.error = error.localizedDescription }
        }
    }

    func games(on day: Date, days: [Date]) -> [NhlGame] {
        guard let first = days.first, let last = days.last else { return [] }
        let calendar = Calendar.current
        let keys = [Sports.dayKey(calendar.date(byAdding: .day, value: -1, to: first) ?? first), Sports.dayKey(last)]
        var seen = Set<Int>()
        let all = keys.flatMap { weeks[$0] ?? [] }.filter { seen.insert($0.id).inserted }
        return all.filter { calendar.isDate($0.start, inSameDayAs: day) }.sorted { $0.start < $1.start }
    }
}

struct HockeyView: View {
    @Environment(AppModel.self) private var model
    let channels: [Item]
    @State private var hockey = HockeyModel()
    @State private var weekStart = Calendar.current.startOfDay(for: Date())
    @State private var selected = Calendar.current.startOfDay(for: Date())
    @State private var myTeamOnly = false

    private var days: [Date] { (0..<7).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: weekStart) } }

    var body: some View {
        let today = Calendar.current.startOfDay(for: Date())
        let favorite = model.settings.favoriteTeam
        let games = hockey.games(on: selected, days: days).filter { !myTeamOnly || favorite.isEmpty || $0.awayTeam.abbrev == favorite || $0.homeTeam.abbrev == favorite }
        VStack(spacing: 0) {
            HStack {
                Button { shift(-1) } label: { Label("Earlier", systemImage: "chevron.left") }
                Spacer()
                Text("\(Format.shortDay(days.first ?? today)) – \(Format.shortDay(days.last ?? today))").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                Spacer()
                Button { shift(1) } label: { HStack(spacing: 4) { Text("Later"); Image(systemName: "chevron.right") } }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16).padding(.bottom, 8)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(days, id: \.self) { day in
                        let count = hockey.games(on: day, days: days).count
                        Button { selected = day } label: {
                            HStack(spacing: 6) {
                                Text(Calendar.current.isDate(day, inSameDayAs: today) ? "Today" : Format.weekday(day))
                                if count > 0 { Text("\(count) \(count == 1 ? "game" : "games")").font(.caption).opacity(0.65) }
                            }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 13).padding(.vertical, 7)
                            .background(Calendar.current.isDate(day, inSameDayAs: selected) ? AnyShapeStyle(Theme.invert) : Theme.surfaceStrong, in: Capsule())
                            .foregroundStyle(Calendar.current.isDate(day, inSameDayAs: selected) ? Theme.invertFg : Theme.text)
                        }
                    }
                    if !favorite.isEmpty {
                        Button { myTeamOnly.toggle() } label: {
                            Label("My team", systemImage: myTeamOnly ? "star.fill" : "star").font(.subheadline.weight(.semibold)).padding(.horizontal, 13).padding(.vertical, 7)
                                .background(myTeamOnly ? AnyShapeStyle(Theme.accent) : Theme.surfaceStrong, in: Capsule()).foregroundStyle(myTeamOnly ? Theme.accentFg : Theme.text)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 10)

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 12)], spacing: 12) {
                    ForEach(games) { GameCard(game: $0, channels: channels) }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
                if let error = hockey.error, games.isEmpty { ErrorNote(message: error) }
                else if hockey.loading && games.isEmpty { ProgressView().padding(40) }
                else if games.isEmpty { Text("No NHL games this day.").foregroundStyle(Theme.muted).padding(40) }
            }
        }
        .task(id: weekStart) { await hockey.load(days: days) }
    }

    private func shift(_ weeks: Int) {
        guard let next = Calendar.current.date(byAdding: .day, value: weeks * 7, to: weekStart) else { return }
        weekStart = next
        selected = next
    }
}

private struct GameCard: View {
    @Environment(AppModel.self) private var model
    let game: NhlGame
    let channels: [Item]

    var body: some View {
        let options = Sports.watchOptions(for: game, channels: channels)
        let best = options.first?.channel
        VStack(spacing: 0) {
            Button { if let best { model.playback.play(best) } } label: {
                HStack(spacing: 8) {
                    team(game.awayTeam, alignment: .leading)
                    VStack(spacing: 2) {
                        if game.isLive || game.isOver {
                            Text("\(game.awayTeam.score ?? 0) – \(game.homeTeam.score ?? 0)").font(.title3.weight(.bold)).monospacedDigit()
                        } else {
                            Text(Format.time(game.start)).font(.headline.weight(.bold))
                        }
                        Text(game.isLive ? "LIVE" : game.isOver ? "FINAL" : "AT").font(.caption2.weight(.bold)).kerning(0.8).foregroundStyle(game.isLive ? Color.red : Theme.muted)
                    }
                    .frame(width: 84)
                    team(game.homeTeam, alignment: .trailing)
                }
                .padding(.horizontal, 14).padding(.vertical, 14)
            }
            .buttonStyle(.plain)
            .disabled(best == nil || game.isOver)

            Divider().overlay(Theme.line)
            HStack(spacing: 8) {
                if game.isOver {
                    Text(game.venue?.value ?? "").font(.caption).foregroundStyle(Theme.muted)
                } else if options.isEmpty {
                    Text("Not on your channels" + networkNote).font(.caption).foregroundStyle(Theme.muted)
                } else {
                    Text(game.isLive ? "Watch" : "On").font(.caption).foregroundStyle(Theme.muted)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(options.prefix(5), id: \.channel.id) { option in
                                Button { model.playback.play(option.channel) } label: {
                                    Text(shortName(option.channel)).font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(option.airing ? AnyShapeStyle(Theme.accent.opacity(0.5)) : Theme.surfaceStrong, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(game.isLive ? Color.red.opacity(0.6) : Theme.line, lineWidth: 1))
        .opacity(game.isOver ? 0.75 : 1)
    }

    private var networkNote: String {
        let names = Array(Set((game.tvBroadcasts ?? []).filter { $0.countryCode == "CA" }.map(\.network))).sorted()
        return names.isEmpty ? "" : " · " + names.joined(separator: ", ")
    }

    private func shortName(_ channel: Item) -> String {
        var name = channel.name
        if let range = name.range(of: #"^[A-Za-z]{2} ?[A-Za-z]{2}:\s*"#, options: .regularExpression) { name.removeSubrange(range) }
        name = name.replacingOccurrences(of: #"\bHD\b"#, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespaces)
        return [channel.channelNumber, name].compactMap { $0 }.joined(separator: " ")
    }

    private func team(_ team: NhlGame.Team, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            ZStack {
                Circle().fill(Theme.tile(team.abbrev))
                Text(team.abbrev).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.text.opacity(0.85))
                if let url = Sports.logoURL(team.abbrev) { CachedImage(url: url, contentMode: .fit).padding(2) }
            }
            .frame(width: 44, height: 44)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.clear))
            Text(team.commonName.value).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            Text(team.placeName.value).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
        .contextMenu {
            Button { model.settings.favoriteTeam = team.abbrev } label: { Label("Follow \(team.commonName.value)", systemImage: "star") }
            if model.settings.favoriteTeam == team.abbrev { Button(role: .destructive) { model.settings.favoriteTeam = "" } label: { Label("Stop following", systemImage: "star.slash") } }
        }
    }
}
