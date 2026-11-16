import SwiftUI

/// The download control on a title: start, watch the progress, or remove.
struct DownloadButton: View {
    @Environment(AppModel.self) private var model
    let item: Item
    private var downloads: DownloadManager { .shared }

    var body: some View {
        if item.isPlayable, !item.isChannel {
            let record = downloads.record(for: item.id)
            Menu {
                switch record?.state {
                case .done:
                    Button(role: .destructive) { downloads.remove(item.id) } label: { Label("Remove download", systemImage: "trash") }
                case .downloading, .queued:
                    Button(role: .destructive) { downloads.remove(item.id) } label: { Label("Cancel download", systemImage: "xmark") }
                default:
                    ForEach([(120, "Original quality"), (8, "High (8 Mbps)"), (4, "Medium (4 Mbps)"), (1, "Small (1 Mbps)")], id: \.0) { option in
                        Button { begin(maxBitrate: option.0 * 1_000_000) } label: { Text(option.1) }
                    }
                }
            } label: {
                ZStack {
                    Circle().fill(Theme.surfaceStrong)
                    switch record?.state {
                    case .done: Image(systemName: "checkmark").font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.accent)
                    case .downloading:
                        Circle().stroke(Theme.line, lineWidth: 3).padding(11)
                        Circle().trim(from: 0, to: max(0.05, record?.progress ?? 0)).stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90)).padding(11)
                    default: Image(systemName: "arrow.down.to.line").font(.system(size: 17, weight: .semibold))
                    }
                }
                .frame(width: 44, height: 44)
            }
        }
    }

    private func begin(maxBitrate: Int) {
        guard let client = model.client else { return }
        Task { @MainActor in
            // Through the queue, so a title waits its turn behind a season already downloading.
            downloads.enqueue([item], client: client, maxBitrate: maxBitrate, serverName: await client.serverName())
            model.say("Downloading \(item.name)")
        }
    }
}

struct DownloadsView: View {
    @Environment(AppModel.self) private var model
    private var downloads: DownloadManager { .shared }

    var body: some View {
        List {
            if downloads.records.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle").font(.system(size: 42)).foregroundStyle(Theme.muted)
                    Text("Nothing downloaded yet").font(.headline)
                    Text("Use the download button on a movie or episode to watch it without a connection.").font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 40).listRowBackground(Color.clear)
            }
            ForEach(downloads.records) { record in
                Button { play(record) } label: { row(record) }
                    .buttonStyle(.plain)
                    .listRowBackground(RowBackground())
                    .swipeActions { Button(role: .destructive) { downloads.remove(record.id) } label: { Label("Delete", systemImage: "trash") }.tint(.red) }
            }
            if !downloads.records.isEmpty {
                Section { Text("\(ByteCountFormatter.string(fromByteCount: downloads.totalBytes, countStyle: .file)) on this device").font(.footnote).foregroundStyle(Theme.muted) }
                    .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden).listRowBackground(RowBackground())
        .navigationTitle("Downloads")
        .screenBackground()
    }

    private func row(_ record: DownloadRecord) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Rectangle().fill(Theme.tile(record.item.seriesName ?? record.item.name))
                if let url = downloads.posterURL(record), let image = UIImage(contentsOfFile: url.path) { Image(uiImage: image).resizable().scaledToFill() }
            }
            .frame(width: 54, height: 80).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(record.item.isEpisode ? (record.item.seriesName ?? record.item.name) : record.item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                if record.item.isEpisode { Text([record.item.episodeCode, record.item.name].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
                switch record.state {
                case .queued:
                    Text("Waiting to download…").font(.caption).foregroundStyle(Theme.muted)
                case .downloading:
                    ProgressBar(value: record.progress).padding(.top, 2)
                    Text(record.progress > 0 ? "\(Int(record.progress * 100))% · \(size(record.bytes))" : "Preparing… \(size(record.bytes))").font(.caption2).foregroundStyle(Theme.muted)
                case .done:
                    Text("\(Format.runtime(record.item.seconds)) · \(size(record.bytes))").font(.caption).foregroundStyle(Theme.muted)
                case .failed:
                    Text("Download failed\(record.reason.map { ": \($0)" } ?? ""). Swipe to remove and try again.").font(.caption).foregroundStyle(.red)
                }
            }
            Spacer(minLength: 0)
            if record.state == .done { Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(Theme.accent) }
        }
    }

    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    private func play(_ record: DownloadRecord) {
        guard record.state == .done else { return }
        model.playback.playDownload(record)
    }
}
