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
            Picker("Section", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).padding(.horizontal, 16).padding(.bottom, 8)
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


/// Watch stats from the Playback Reporting plugin, as on the desktop dashboard.
private struct StatsSection: View {
    @Environment(AppModel.self) private var model
    @State private var days = 30
    @State private var totals: [String] = []
    @State private var people: [[String]] = []
    @State private var movies: [[String]] = []
    @State private var shows: [[String]] = []
    @State private var clients: [[String]] = []
    @State private var methods: [[String]] = []
    @State private var recent: [[String]] = []
    @State private var state = "Loading…"

    var body: some View {
        Section {
            Picker("Range", selection: $days) { Text("7 days").tag(7); Text("30 days").tag(30); Text("90 days").tag(90); Text("All time").tag(0) }.pickerStyle(.segmented)
        }
        .task(id: days) { await load() }
        if totals.isEmpty { Section { Text(state).foregroundStyle(Theme.muted) } }
        else {
            Section("Overview") {
                stat("Plays", totals[0]); stat("Watch time", hours(totals[1])); stat("People", totals[2]); stat("Movies watched", totals[4]); stat("Episodes watched", totals[5])
            }
            list("Top viewers", people) { "\($0[1]) plays · \(hours($0[2]))" } name: { $0[0] }
            list("Top movies", movies) { "\($0[2]) plays" } name: { $0[1] }
            list("Top shows", shows) { "\($0[2]) plays" } name: { $0[1] }
            list("Apps", clients) { "\($0[1]) plays" } name: { $0[0] }
            list("Play methods", methods) { "\($0[1]) plays" } name: { $0[0] }
            list("Recent", recent) { "\($0[1]) · \($0[5]) · \($0[6])" } name: { $0[4] }
        }
    }

    private func stat(_ name: String, _ value: String) -> some View { HStack { Text(name); Spacer(); Text(value).foregroundStyle(Theme.muted) } }
    private func hours(_ seconds: String) -> String { let s = Double(seconds) ?? 0; return s >= 3600 ? String(format: "%.1f h", s / 3600) : "\(Int(s / 60)) min" }

    @ViewBuilder
    private func list(_ title: String, _ rows: [[String]], detail: @escaping ([String]) -> String, name: @escaping ([String]) -> String) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 2) { Text(name(rows[index])).lineLimit(1); Text(detail(rows[index])).font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
                }
            }
        }
    }

    private func load() async {
        guard let client = model.client else { return }
        let where_ = days > 0 ? "WHERE DateCreated >= datetime('now', 'localtime', '-\(days) days')" : "WHERE 1 = 1"
        let seconds = "SUM(CASE WHEN PlayDuration BETWEEN 0 AND 172800 THEN PlayDuration ELSE 0 END)"
        let sum = "CAST(\(seconds) AS TEXT)"
        do {
            async let t = client.playbackQuery("SELECT COUNT(*), \(sum), COUNT(DISTINCT UserId), COUNT(DISTINCT ItemId), COUNT(DISTINCT CASE WHEN ItemType = 'Movie' THEN ItemId END), COUNT(DISTINCT CASE WHEN ItemType = 'Episode' THEN ItemId END) FROM PlaybackActivity \(where_)")
            async let p = client.playbackQuery("SELECT UserId, COUNT(*), \(sum) FROM PlaybackActivity \(where_) GROUP BY UserId ORDER BY \(seconds) DESC LIMIT 8")
            async let m = client.playbackQuery("SELECT ItemId, ItemName, COUNT(*) AS plays FROM PlaybackActivity \(where_) AND ItemType = 'Movie' GROUP BY ItemId ORDER BY plays DESC LIMIT 10")
            async let sh = client.playbackQuery("SELECT MAX(ItemId), substr(ItemName, 1, instr(ItemName, ' - s') - 1) AS series, COUNT(*) AS plays FROM PlaybackActivity \(where_) AND ItemType = 'Episode' AND instr(ItemName, ' - s') > 1 GROUP BY series ORDER BY plays DESC LIMIT 10")
            async let c = client.playbackQuery("SELECT ClientName, COUNT(*) AS plays FROM PlaybackActivity \(where_) GROUP BY ClientName ORDER BY plays DESC LIMIT 8")
            async let me = client.playbackQuery("SELECT CASE WHEN PlaybackMethod LIKE 'Transcode%' THEN 'Transcode' ELSE PlaybackMethod END AS method, COUNT(*) AS plays FROM PlaybackActivity \(where_) GROUP BY method ORDER BY plays DESC")
            async let r = client.playbackQuery("SELECT DateCreated, UserId, ItemId, ItemType, ItemName, PlaybackMethod, ClientName FROM PlaybackActivity \(where_) ORDER BY DateCreated DESC LIMIT 15")
            let (tt, pp, mm, ss, cc, mt, rr) = try await (t, p, m, sh, c, me, r)
            totals = tt.first ?? []; people = pp; movies = mm; shows = ss; clients = cc; methods = mt; recent = rr
            if totals.count < 6 { totals = []; state = "No plays recorded yet." }
        } catch { totals = []; state = "Couldn't load stats: \((error as? APIError)?.message ?? error.localizedDescription)" }
    }
}
