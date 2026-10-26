import SwiftUI

/// The TV guide: channels down the side, time across, programmes as blocks.
struct GuideView: View {
    @Environment(AppModel.self) private var model
    let channels: [Item]

    private let rowHeight: CGFloat = 62
    private let channelWidth: CGFloat = 78
    private let pointsPerMinute: CGFloat = 4
    private let hours = 6
    private let headerHeight: CGFloat = 32

    @State private var offsetHours = 0
    @State private var programs: [String: [Program]] = [:]
    @State private var loading = false
    @State private var failure: String?
    @State private var selected: Selection?

    struct Selection: Identifiable { let id = UUID(); let channel: Item; let program: Program }

    private var start: Date {
        var date = Date()
        let calendar = Calendar.current
        let minutes = calendar.component(.minute, from: date)
        date = calendar.date(bySettingHour: calendar.component(.hour, from: date), minute: minutes < 30 ? 0 : 30, second: 0, of: date) ?? date
        return date.addingTimeInterval(Double(offsetHours) * 3600)
    }

    private var end: Date { start.addingTimeInterval(Double(hours) * 3600) }
    private var width: CGFloat { CGFloat(hours * 60) * pointsPerMinute }

    var body: some View {
        VStack(spacing: 0) {
            nav
            if let failure { Text(failure).font(.footnote).foregroundStyle(.red).padding(.bottom, 6) }
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    LazyVStack(spacing: 0) {
                        Color.clear.frame(height: headerHeight)
                        ForEach(channels) { channelCell($0) }
                    }
                    .frame(width: channelWidth)
                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(spacing: 0) {
                            timeHeader
                            LazyVStack(spacing: 0) { ForEach(channels) { programRow($0) } }
                        }
                        .overlay(alignment: .topLeading) { nowLine }
                    }
                }
            }
        }
        .task(id: offsetHours) { await load() }
        .sheet(item: $selected) { ProgramSheet(selection: $0) }
    }

    // MARK: Pieces

    private var nav: some View {
        HStack {
            Button { offsetHours = max(0, offsetHours - 3) } label: { Label("Earlier", systemImage: "chevron.left").labelStyle(.titleAndIcon) }
                .disabled(offsetHours <= 0)
            Spacer()
            Text(Format.day(start)).font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
            Spacer()
            Button { offsetHours = min(7 * 24, offsetHours + 3) } label: { HStack(spacing: 4) { Text("Later"); Image(systemName: "chevron.right") } }
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    private var timeHeader: some View {
        HStack(spacing: 0) {
            ForEach(0..<(hours * 2), id: \.self) { slot in
                Text(Format.time(start.addingTimeInterval(Double(slot) * 1800)))
                    .font(.caption).foregroundStyle(Theme.muted)
                    .padding(.leading, 6)
                    .frame(width: 30 * pointsPerMinute, height: headerHeight, alignment: .leading)
                    .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
            }
        }
    }

    private func channelCell(_ channel: Item) -> some View {
        Button { model.playback.play(channel) } label: {
            VStack(spacing: 3) {
                ChannelLogo(channel: channel, size: 36)
                Text(shortName(channel)).font(.caption2.weight(.semibold)).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 4)
            }
            .frame(width: channelWidth, height: rowHeight)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
        .buttonStyle(.plain)
    }

    /// "CA EN: ROGERS SPORTSNET ONE HD" is a lot for a narrow column.
    private func shortName(_ channel: Item) -> String {
        var name = channel.name
        if let range = name.range(of: #"^[A-Za-z]{2} ?[A-Za-z]{2}:\s*"#, options: .regularExpression) { name.removeSubrange(range) }
        return name.replacingOccurrences(of: #"\bHD\b"#, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespaces)
    }

    private func programRow(_ channel: Item) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(.clear).frame(width: width, height: rowHeight)
            ForEach(programs[channel.id] ?? []) { program in
                let box = place(program)
                if box.width > 0 { programBlock(channel, program, compact: box.width < 70).frame(width: box.width, height: rowHeight - 6).offset(x: box.left, y: 3) }
            }
        }
        .frame(width: width, height: rowHeight)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func programBlock(_ channel: Item, _ program: Program, compact: Bool) -> some View {
        let airing = program.isAiring(at: Date())
        return Button {
            if airing { model.playback.play(channel) } else { selected = Selection(channel: channel, program: program) }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                if !compact {
                    Text(program.name).font(.footnote.weight(.semibold)).lineLimit(1)
                    Text("\(Format.time(program.startDate)) – \(Format.time(program.endDate))").font(.caption2).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            .padding(.horizontal, compact ? 0 : 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(airing ? AnyShapeStyle(Theme.accent.opacity(0.4)) : Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { selected = Selection(channel: channel, program: program) } label: { Label("Details", systemImage: "info.circle") }
            Button { model.playback.play(channel) } label: { Label("Watch channel", systemImage: "play.fill") }
        }
    }

    private var nowLine: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let x = CGFloat(context.date.timeIntervalSince(start) / 60) * pointsPerMinute
            Rectangle().fill(.red).frame(width: 2)
                .frame(maxHeight: .infinity)
                .offset(x: x)
                .opacity(x > 0 && x < width ? 1 : 0)
                .allowsHitTesting(false)
        }
    }

    private func place(_ program: Program) -> (left: CGFloat, width: CGFloat) {
        let from = max(program.startDate, start)
        let to = min(program.endDate, end)
        return (CGFloat(from.timeIntervalSince(start) / 60) * pointsPerMinute, max(0, CGFloat(to.timeIntervalSince(from) / 60) * pointsPerMinute - 3))
    }

    // MARK: Data

    private func load() async {
        guard let client = model.client else { return }
        loading = true
        defer { loading = false }
        let windowStart = start, windowEnd = end
        let ids = channels.map(\.id)
        do {
            var all: [Program] = []
            for chunk in stride(from: 0, to: ids.count, by: 100) {
                all += try await client.livePrograms(channelIds: Array(ids[chunk..<min(chunk + 100, ids.count)]), from: windowStart, to: windowEnd)
            }
            if Task.isCancelled { return }
            programs = Dictionary(grouping: all, by: { $0.channelId ?? "" }).mapValues { $0.sorted { $0.startDate < $1.startDate } }
            failure = nil
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct ProgramSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let selection: GuideView.Selection

    var body: some View {
        let program = selection.program
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        ChannelLogo(channel: selection.channel)
                        VStack(alignment: .leading) {
                            Text([selection.channel.channelNumber, selection.channel.name].compactMap { $0 }.joined(separator: " ")).font(.footnote).foregroundStyle(Theme.muted)
                            Text(program.name).font(.title3.weight(.bold))
                        }
                    }
                    if let episode = program.episodeTitle { Text(episode).font(.subheadline).foregroundStyle(.white.opacity(0.8)) }
                    Text("\(Format.day(program.startDate)) · \(Format.time(program.startDate)) – \(Format.time(program.endDate))").font(.footnote).foregroundStyle(Theme.muted)
                    if let overview = program.overview { Text(overview).font(.body) }
                    Button { dismiss(); model.playback.play(selection.channel) } label: {
                        Label(program.isAiring(at: Date()) ? "Watch now" : "Watch channel", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).foregroundStyle(.black)
                    }
                }
                .padding(20)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .screenBackground()
        }
        .presentationDetents([.medium, .large])
    }
}
