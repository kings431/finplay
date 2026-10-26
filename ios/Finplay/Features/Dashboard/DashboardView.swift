import Charts
import SwiftUI

/// The server dashboard: who is watching, libraries, scheduled tasks, users and devices.
struct DashboardView: View {
    private enum Tab: String, CaseIterable { case sessions = "Sessions", stats = "Stats", libraries = "Libraries", tasks = "Tasks", users = "Users", devices = "Devices" }

    @Environment(AppModel.self) private var model
    @State private var tab: Tab = .sessions
    @State private var rows: [[String: Any]] = []
    @State private var loaded = false
    @State private var failed = false
    @State private var showIdle = false
    @State private var note = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Tab.allCases, id: \.self) { entry in
                        Button { tab = entry } label: {
                            Text(entry.rawValue).font(.subheadline.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 9)
                                .background(tab == entry ? AnyShapeStyle(Theme.invert) : Theme.surfaceStrong, in: Capsule())
                                .foregroundStyle(tab == entry ? Theme.invertFg : Theme.text)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 2)
            }
            .frame(height: 46)
            .padding(.bottom, 6)
            List {
                if failed { Text("Couldn't load this. The account may not be an administrator.").foregroundStyle(Theme.muted) }
                else if !loaded { HStack { ProgressView(); Text("Loading…").foregroundStyle(Theme.muted) } }
                switch tab {
                case .sessions: sessions
                case .stats: StatsSection()
                case .libraries: libraries
                case .tasks: tasks
                case .users: users
                case .devices: devices
                }
                if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(Theme.muted) }
            }
            .scrollContentBackground(.hidden).listRowBackground(RowBackground())
        }
        .navigationTitle("Dashboard")
        .navigationBarTitleDisplayMode(.inline)
        .screenBackground()
        .task(id: tab) {
            loaded = false; rows = []; failed = false
            while !Task.isCancelled {
                await load()
                guard tab == .sessions || tab == .tasks else { return }
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .refreshable { await load() }
    }

    private func text(_ row: [String: Any], _ key: String) -> String { row[key] as? String ?? "" }
    private func dict(_ row: [String: Any], _ key: String) -> [String: Any] { row[key] as? [String: Any] ?? [:] }

    private func load() async {
        guard let client = model.client else { return }
        let path: String
        switch tab {
        case .sessions: path = "/Sessions"
        case .stats: loaded = true; return
        case .libraries: path = "/Library/VirtualFolders"
        case .tasks: path = "/ScheduledTasks"
        case .users: path = "/Users"
        case .devices: path = "/Devices"
        }
        do {
            let json = try await client.adminJSON("GET", path)
            if let list = json as? [[String: Any]] { rows = list }
            else if let object = json as? [String: Any], let items = object["Items"] as? [[String: Any]] { rows = items }
            failed = false
        } catch { failed = true }
        loaded = true
    }

    private func act(_ method: String, _ path: String, query: [String: String] = [:], say: String) {
        guard let client = model.client else { return }
        Task { @MainActor in
            do { _ = try await client.adminJSON(method, path, query: query); note = say } catch { note = "The server didn't accept that." }
            try? await Task.sleep(for: .seconds(1)); await load()
        }
    }

    // MARK: Sections

    @ViewBuilder private var sessions: some View {
        let playing = rows.filter { $0["NowPlayingItem"] != nil }
        let idle = rows.filter { $0["NowPlayingItem"] == nil }
        Section("Now playing") {
            if loaded && playing.isEmpty { Text("Nobody is watching.").foregroundStyle(Theme.muted) }
            ForEach(playing.indices, id: \.self) { index in sessionCard(playing[index]) }
        }
        Section {
            Toggle("Show idle sessions (\(idle.count))", isOn: $showIdle).tint(.green)
            if showIdle {
                ForEach(idle.indices, id: \.self) { index in
                    let row = idle[index]
                    VStack(alignment: .leading, spacing: 2) {
                        Text(text(row, "UserName").isEmpty ? "Unknown" : text(row, "UserName"))
                        Text([text(row, "Client"), text(row, "DeviceName")].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
    }

    private func sessionCard(_ row: [String: Any]) -> some View {
        let item = dict(row, "NowPlayingItem"), state = dict(row, "PlayState")
        let ticks = (state["PositionTicks"] as? NSNumber)?.doubleValue ?? 0
        let total = (item["RunTimeTicks"] as? NSNumber)?.doubleValue ?? 0
        let paused = state["IsPaused"] as? Bool ?? false
        let id = text(row, "Id")
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text(item, "SeriesName").isEmpty ? text(item, "Name") : "\(text(item, "SeriesName")) · \(text(item, "Name"))").font(.headline).lineLimit(2)
                    Text("\(text(row, "UserName")) · \(text(row, "Client")) · \(text(row, "DeviceName"))").font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer()
                Text(state["PlayMethod"] as? String ?? "").font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3).background(Theme.surfaceStrong, in: Capsule())
            }
            if total > 0 { ProgressBar(value: ticks / total) }
            HStack(spacing: 18) {
                Text("\(Format.clock(ticks / 10_000_000)) / \(Format.clock(total / 10_000_000))").font(.caption).foregroundStyle(Theme.muted)
                Spacer()
                if row["SupportsRemoteControl"] as? Bool == true {
                    Button { act("POST", "/Sessions/\(id)/Playing/PlayPause", say: paused ? "Resumed" : "Paused") } label: { Image(systemName: paused ? "play.fill" : "pause.fill") }
                    Button { act("POST", "/Sessions/\(id)/Playing/Stop", say: "Stopped") } label: { Image(systemName: "stop.fill") }
                    Button { act("POST", "/Sessions/\(id)/Message", query: ["Text": "Hello from the dashboard", "TimeoutMs": "4000"], say: "Message sent") } label: { Image(systemName: "bubble.left") }
                }
            }
            .buttonStyle(.borderless).foregroundStyle(Theme.text)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var libraries: some View {
        Section {
            Button { act("POST", "/Library/Refresh", say: "Scanning all libraries") } label: { Label("Scan all libraries", systemImage: "arrow.clockwise") }
        }
        Section("Libraries") {
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(text(row, "Name")).font(.headline)
                        Text(((row["Locations"] as? [String]) ?? []).joined(separator: ", ")).font(.caption).foregroundStyle(Theme.muted).lineLimit(2)
                    }
                    Spacer()
                    Button { act("POST", "/Items/\(text(row, "ItemId"))/Refresh", query: ["Recursive": "true", "MetadataRefreshMode": "Default", "ImageRefreshMode": "Default"], say: "Scanning \(text(row, "Name"))") } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    @ViewBuilder private var tasks: some View {
        ForEach(rows.indices, id: \.self) { index in
            let row = rows[index]
            let running = text(row, "State") == "Running"
            let id = text(row, "Id")
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(text(row, "Name")).font(.headline)
                        Text(text(row, "Category")).font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if running {
                        Button { act("DELETE", "/ScheduledTasks/Running/\(id)", say: "Stopped") } label: { Image(systemName: "stop.fill") }.buttonStyle(.borderless)
                    } else {
                        Button { act("POST", "/ScheduledTasks/Running/\(id)", say: "Started \(text(row, "Name"))") } label: { Image(systemName: "play.fill") }.buttonStyle(.borderless)
                    }
                }
                if running { ProgressBar(value: ((row["CurrentProgressPercentage"] as? NSNumber)?.doubleValue ?? 0) / 100) }
                else if let status = dict(row, "LastExecutionResult")["Status"] as? String { Text("Last run: \(status)").font(.caption).foregroundStyle(Theme.muted) }
            }
        }
    }

    @ViewBuilder private var users: some View {
        ForEach(rows.indices, id: \.self) { index in
            let row = rows[index]
            let policy = dict(row, "Policy")
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(text(row, "Name")).font(.headline)
                    if policy["IsAdministrator"] as? Bool == true { Text("Admin").font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2).background(Theme.surfaceStrong, in: Capsule()) }
                    if policy["IsDisabled"] as? Bool == true { Text("Disabled").font(.caption2.weight(.bold)).foregroundStyle(.red) }
                }
                Text(lastSeen(text(row, "LastActivityDate"))).font(.caption).foregroundStyle(Theme.muted)
            }
        }
    }

    @ViewBuilder private var devices: some View {
        ForEach(rows.indices, id: \.self) { index in
            let row = rows[index]
            VStack(alignment: .leading, spacing: 2) {
                Text(text(row, "Name")).font(.headline)
                Text("\(text(row, "AppName")) \(text(row, "AppVersion")) · \(text(row, "LastUserName")) · \(lastSeen(text(row, "DateLastActivity")))").font(.caption).foregroundStyle(Theme.muted)
            }
        }
    }

    private func lastSeen(_ iso: String) -> String {
        guard let date = JellyDate.parse(iso) else { return "Never seen" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}


/// Watch stats from the Playback Reporting plugin, drawn as on the desktop dashboard.
private struct StatsSection: View {
    @Environment(AppModel.self) private var model
    @State private var days = 30
    @State private var totals: [String] = []
    @State private var timeline: [(label: String, plays: Int, hours: Double)] = []
    @State private var hourly: [Int: Int] = [:]
    @State private var people: [[String]] = []
    @State private var movies: [[String]] = []
    @State private var shows: [[String]] = []
    @State private var clients: [[String]] = []
    @State private var methods: [[String]] = []
    @State private var recent: [[String]] = []
    @State private var state = "Loading…"

    var body: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach([(7, "7 days"), (30, "30 days"), (90, "90 days"), (0, "All time")], id: \.0) { range in
                        Button { days = range.0 } label: {
                            Text(range.1).font(.footnote.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 7)
                                .background(days == range.0 ? AnyShapeStyle(Theme.invert) : Theme.surfaceStrong, in: Capsule())
                                .foregroundStyle(days == range.0 ? Theme.invertFg : Theme.text)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
        }
        .task(id: days) { await load() }
        if totals.isEmpty { Section { Text(state).foregroundStyle(Theme.muted) } }
        else {
            Section {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    tile("Plays", totals[0], "play.fill")
                    tile("Watch time", hours(totals[1]), "clock.fill")
                    tile("People", totals[2], "person.2.fill")
                    tile("Titles", totals[3], "film.stack.fill")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)).listRowBackground(Color.clear)
            }
            if !timeline.isEmpty {
                Section("Plays over time") {
                    Chart(timeline, id: \.label) { point in
                        BarMark(x: .value("Date", point.label), y: .value("Plays", point.plays)).foregroundStyle(Theme.accent.gradient).cornerRadius(3)
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(Theme.line); AxisValueLabel().foregroundStyle(Theme.muted) } }
                    .frame(height: 150).padding(.top, 6)
                    HStack { Text(timeline.first?.label ?? ""); Spacer(); Text(timeline.last?.label ?? "") }.font(.caption).foregroundStyle(Theme.muted)
                }
            }
            if !hourly.isEmpty {
                Section("Busiest hours") {
                    Chart(0..<24, id: \.self) { hour in
                        BarMark(x: .value("Hour", hour), y: .value("Plays", hourly[hour] ?? 0)).foregroundStyle(Theme.accent.opacity(0.85)).cornerRadius(2)
                    }
                    .chartXAxis { AxisMarks(values: [0, 6, 12, 18, 23]) { value in AxisValueLabel { Text(hourLabel(value.as(Int.self) ?? 0)).foregroundStyle(Theme.muted) } } }
                    .chartYAxis(.hidden)
                    .frame(height: 110).padding(.vertical, 6)
                }
            }
            if !methods.isEmpty {
                Section("How it plays") {
                    Chart(methods.indices, id: \.self) { index in
                        SectorMark(angle: .value("Plays", Double(methods[index][1]) ?? 0), innerRadius: .ratio(0.6), angularInset: 2).foregroundStyle(by: .value("Method", methods[index][0])).cornerRadius(4)
                    }
                    .chartForegroundStyleScale(domain: methods.map { $0[0] }, range: methods.map { $0[0] == "DirectPlay" ? Color.green : $0[0] == "DirectStream" ? Color.blue : Color.orange })
                    .frame(height: 170).padding(.vertical, 6)
                }
            }
            ranked("Top viewers", people, name: { $0[0] }, value: { Double($0[2]) ?? 0 }, label: { hours($0[2]) })
            ranked("Top movies", movies, name: { $0[1] }, value: { Double($0[2]) ?? 0 }, label: { "\($0[2]) plays" })
            ranked("Top shows", shows, name: { $0[1] }, value: { Double($0[2]) ?? 0 }, label: { "\($0[2]) plays" })
            ranked("Apps", clients, name: { $0[0] }, value: { Double($0[1]) ?? 0 }, label: { "\($0[1]) plays" })
            Section("Recent") {
                ForEach(recent.indices, id: \.self) { index in
                    let row = recent[index]
                    VStack(alignment: .leading, spacing: 2) { Text(row[4]).lineLimit(1); Text("\(row[1]) · \(row[5]) · \(row[6])").font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
                }
            }
        }
    }

    private func tile(_ title: String, _ value: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).font(.footnote).foregroundStyle(Theme.muted)
            Text(value).font(.system(size: 26, weight: .bold)).minimumScaleFactor(0.7).lineLimit(1)
            Text(title).font(.footnote).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func ranked(_ title: String, _ rows: [[String]], name: @escaping ([String]) -> String, value: @escaping ([String]) -> Double, label: @escaping ([String]) -> String) -> some View {
        if !rows.isEmpty {
            let top = max(rows.map(value).max() ?? 1, 1)
            Section(title) {
                ForEach(rows.indices, id: \.self) { index in
                    let row = rows[index]
                    VStack(alignment: .leading, spacing: 5) {
                        HStack { Text(name(row)).lineLimit(1); Spacer(); Text(label(row)).font(.footnote).foregroundStyle(Theme.muted) }
                        GeometryReader { proxy in
                            Capsule().fill(Theme.accent.opacity(0.85)).frame(width: max(4, proxy.size.width * value(row) / top), height: 4)
                        }
                        .frame(height: 4)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func hours(_ seconds: String) -> String { let s = Double(seconds) ?? 0; return s >= 3600 ? String(format: "%.1f h", s / 3600) : "\(Int(s / 60)) min" }
    private func hourLabel(_ hour: Int) -> String { hour == 0 ? "12a" : hour < 12 ? "\(hour)a" : hour == 12 ? "12p" : "\(hour - 12)p" }

    private func load() async {
        guard let client = model.client else { return }
        let where_ = days > 0 ? "WHERE DateCreated >= datetime('now', 'localtime', '-\(days) days')" : "WHERE 1 = 1"
        let seconds = "SUM(CASE WHEN PlayDuration BETWEEN 0 AND 172800 THEN PlayDuration ELSE 0 END)"
        let sum = "CAST(\(seconds) AS TEXT)"
        let monthly = days == 0 || days > 120
        let bucket = monthly ? "strftime('%Y-%m', DateCreated)" : "date(DateCreated)"
        do {
            async let t = client.playbackQuery("SELECT COUNT(*), \(sum), COUNT(DISTINCT UserId), COUNT(DISTINCT ItemId) FROM PlaybackActivity \(where_)")
            async let tl = client.playbackQuery("SELECT \(bucket) AS bucket, COUNT(*), \(sum) FROM PlaybackActivity \(where_) GROUP BY bucket ORDER BY bucket")
            async let hr = client.playbackQuery("SELECT strftime('%H', DateCreated) AS hour, COUNT(*) FROM PlaybackActivity \(where_) GROUP BY hour")
            async let p = client.playbackQuery("SELECT UserId, COUNT(*), \(sum) FROM PlaybackActivity \(where_) GROUP BY UserId ORDER BY \(seconds) DESC LIMIT 8")
            async let m = client.playbackQuery("SELECT ItemId, ItemName, COUNT(*) AS plays FROM PlaybackActivity \(where_) AND ItemType = 'Movie' GROUP BY ItemId ORDER BY plays DESC LIMIT 10")
            async let sh = client.playbackQuery("SELECT MAX(ItemId), substr(ItemName, 1, instr(ItemName, ' - s') - 1) AS series, COUNT(*) AS plays FROM PlaybackActivity \(where_) AND ItemType = 'Episode' AND instr(ItemName, ' - s') > 1 GROUP BY series ORDER BY plays DESC LIMIT 10")
            async let c = client.playbackQuery("SELECT ClientName, COUNT(*) AS plays FROM PlaybackActivity \(where_) GROUP BY ClientName ORDER BY plays DESC LIMIT 8")
            async let me = client.playbackQuery("SELECT CASE WHEN PlaybackMethod LIKE 'Transcode%' THEN 'Transcode' ELSE PlaybackMethod END AS method, COUNT(*) AS plays FROM PlaybackActivity \(where_) GROUP BY method ORDER BY plays DESC")
            async let r = client.playbackQuery("SELECT DateCreated, UserId, ItemId, ItemType, ItemName, PlaybackMethod, ClientName FROM PlaybackActivity \(where_) ORDER BY DateCreated DESC LIMIT 15")
            let (tt, tlr, hrr, pp, mm, ss, cc, mt, rr) = try await (t, tl, hr, p, m, sh, c, me, r)
            totals = tt.first ?? []
            timeline = tlr.compactMap { $0.count >= 3 ? ($0[0], Int($0[1]) ?? 0, (Double($0[2]) ?? 0) / 3600) : nil }
            hourly = Dictionary(uniqueKeysWithValues: hrr.compactMap { row in row.count >= 2 ? (Int(row[0]).map { ($0, Int(row[1]) ?? 0) }) : nil })
            people = pp; movies = mm; shows = ss; clients = cc; methods = mt; recent = rr
            if totals.count < 4 { totals = []; state = "No plays recorded yet." }
        } catch { totals = []; state = "Couldn't load stats: \((error as? APIError)?.message ?? error.localizedDescription)" }
    }
}
