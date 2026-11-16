import Foundation
import Observation
import UIKit

struct DownloadRecord: Codable, Identifiable, Hashable {
    enum State: String, Codable { case queued, downloading, done, failed }
    var id: String
    var item: Item
    var state: State = .downloading
    var progress: Double = 0
    var bytes: Int64 = 0
    var createdAt = Date()
    var positionSeconds: Double = 0
    var serverName = ""
    /// Why it failed, in words a person can act on.
    var reason: String?
    /// About how big the file will be, to keep room for downloads already running.
    var expectedBytes: Int64?

    var fileName: String { "\(id).mp4" }
    var posterName: String { "\(id).jpg" }
}

/// Offline copies. Files are fetched by a background session, so they keep coming when the app is
/// closed, and are kept in the app's Documents folder.
@Observable
final class DownloadManager: NSObject, URLSessionDownloadDelegate {
    static let shared = DownloadManager()

    private(set) var records: [DownloadRecord] = []
    @ObservationIgnored var backgroundCompletion: (() -> Void)?
    @ObservationIgnored private var session: URLSession!
    /// Titles waiting their turn (a season at once), started a few at a time so the server
    /// isn't asked to convert a whole season together.
    @ObservationIgnored private var waiting: [(item: Item, client: JellyfinClient, maxBitrate: Int, serverName: String)] = []
    private let parallel = 2

    private static var directory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var url = base
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return base
    }
    private var indexURL: URL { Self.directory.appendingPathComponent("index.json") }

    override init() {
        super.init()
        let configuration = URLSessionConfiguration.background(withIdentifier: "com.finplay.ios.downloads")
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        if let data = try? Data(contentsOf: indexURL), let saved = try? JSONDecoder().decode([DownloadRecord].self, from: data) { records = saved }
        // A download that was running when the app was killed either finished or is still going.
        session.getAllTasks { [weak self] tasks in
            guard let self else { return }
            let running = Set(tasks.compactMap(\.taskDescription))
            DispatchQueue.main.async {
                for index in self.records.indices where self.records[index].state == .downloading && !running.contains(self.records[index].id) {
                    self.records[index].state = FileManager.default.fileExists(atPath: self.fileURL(self.records[index]).path) ? .done : .failed
                }
                // The queue lives in memory; what was waiting when the app closed has to be asked for again.
                for index in self.records.indices where self.records[index].state == .queued {
                    self.records[index].state = .failed
                    self.records[index].reason = "The app closed before it started"
                }
                self.save()
            }
        }
    }

    // MARK: Reading

    func record(for id: String) -> DownloadRecord? { records.first { $0.id == id } }
    func fileURL(_ record: DownloadRecord) -> URL { Self.directory.appendingPathComponent(record.fileName) }
    func posterURL(_ record: DownloadRecord) -> URL? {
        let url = Self.directory.appendingPathComponent(record.posterName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    func playableURL(for id: String) -> URL? {
        guard let record = record(for: id), record.state == .done else { return nil }
        let url = fileURL(record)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    var totalBytes: Int64 { records.reduce(0) { $0 + $1.bytes } }

    // MARK: Starting and removing

    /// Downloads these titles a few at a time; the rest wait as "queued". Returns how many were added.
    @MainActor
    @discardableResult
    func enqueue(_ items: [Item], client: JellyfinClient, maxBitrate: Int, serverName: String) -> Int {
        var added = 0
        for item in items where item.isPlayable && !item.isChannel {
            if let state = record(for: item.id)?.state, state != .failed { continue }
            records.removeAll { $0.id == item.id }
            var slim = item
            slim.currentProgram = nil
            slim.mediaSources = nil
            slim.people = nil
            var record = DownloadRecord(id: item.id, item: slim)
            record.state = .queued
            record.serverName = serverName
            records.append(record)
            waiting.append((item, client, maxBitrate, serverName))
            added += 1
        }
        save()
        pump()
        return added
    }

    /// Starts waiting titles while fewer than `parallel` are downloading. Called on the main thread.
    private func pump() {
        var running = records.filter { $0.state == .downloading }.count
        while running < parallel, !waiting.isEmpty {
            let next = waiting.removeFirst()
            guard record(for: next.item.id)?.state == .queued else { continue }
            if let index = records.firstIndex(where: { $0.id == next.item.id }) { records[index].state = .downloading }
            running += 1
            Task { @MainActor in
                do { try await self.start(next.item, client: next.client, maxBitrate: next.maxBitrate, serverName: next.serverName) } catch {
                    if let index = self.records.firstIndex(where: { $0.id == next.item.id }) {
                        self.records[index].state = .failed
                        self.records[index].reason = error.localizedDescription
                    }
                    self.save()
                    self.pump()
                }
            }
        }
    }

    /// Starts an offline copy. A file the phone plays as it is comes down untouched; anything
    /// else is converted by the server to H.264 + AAC at the chosen quality.
    @MainActor
    func start(_ item: Item, client: JellyfinClient, maxBitrate: Int, serverName: String) async throws {
        guard item.isPlayable, !item.isChannel, record(for: item.id)?.state != .done else { return }
        var slim = item
        slim.currentProgram = nil
        slim.mediaSources = nil
        slim.people = nil
        let info = try await client.playbackInfo(item.id, startTicks: 0, maxBitrate: maxBitrate)
        guard let source = info.mediaSources.first else { throw APIError(status: 0, message: "Jellyfin did not return a media source.") }
        let url: URL?
        if source.supportsDirectPlay == true {
            url = client.streamURL(itemId: item.id, source: source, playSessionId: info.playSessionId)
        } else {
            var query = [
                "static": "false", "mediaSourceId": source.id, "ApiKey": client.account.token, "DeviceId": client.deviceId, "VideoCodec": "h264", "AudioCodec": "aac",
                "VideoBitrate": String(max(500_000, Int(Double(maxBitrate) * 0.9))), "AudioBitrate": "192000", "MaxAudioChannels": "2", "TranscodingMaxAudioChannels": "2",
            ]
            if let session = info.playSessionId { query["PlaySessionId"] = session }
            var components = URLComponents(string: "\(client.server)/Videos/\(item.id)/stream.mp4")
            components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            url = components?.url
        }
        guard let url else { throw APIError(status: 0, message: "Jellyfin did not return a downloadable file.") }

        // Check it fits before asking the server for gigabytes the device can't keep.
        let seconds = Double(source.runTimeTicks ?? item.runTimeTicks ?? 0) / 10_000_000
        let direct = source.supportsDirectPlay == true
        let rate = direct ? Double(source.bitrate ?? maxBitrate) : Double(min(source.bitrate ?? maxBitrate, maxBitrate)) + 192_000
        let expected = direct && (source.size ?? 0) > 0 ? source.size! : Int64(rate * seconds / 8 * 1.05)
        let reserved = await MainActor.run { records.filter { $0.state == .downloading && $0.id != item.id }.reduce(Int64(0)) { $0 + max(0, ($1.expectedBytes ?? 0) - $1.bytes) } }
        if let free = Self.freeSpace(), expected > 0, expected + reserved + Self.keepFree > free {
            let available = max(0, free - reserved - Self.keepFree)
            throw APIError(status: 0, message: "Not enough space: needs about \(Self.size(expected)), \(Self.size(available)) free. Try a smaller quality or free up space.")
        }

        var record = DownloadRecord(id: item.id, item: slim)
        record.serverName = serverName
        record.expectedBytes = expected
        await MainActor.run {
            // A queued title keeps its place in the list; a new one goes to the top.
            if let index = records.firstIndex(where: { $0.id == item.id }) { records[index] = record } else { records.insert(record, at: 0) }
            save()
        }

        if let poster = client.primaryURL(item, maxWidth: 400), let (data, _) = try? await URLSession.shared.data(from: poster) {
            try? data.write(to: Self.directory.appendingPathComponent(record.posterName))
        }
        var request = URLRequest(url: url)
        request.setValue(JellyfinClient.authorization(deviceId: client.deviceId, token: client.account.token), forHTTPHeaderField: "Authorization")
        let task = session.downloadTask(with: request)
        task.taskDescription = item.id
        print("[Downloads] start \(item.name): \(source.supportsDirectPlay == true ? "original file" : "converted") \(url.path)")
        task.resume()
        if let playSession = info.playSessionId, source.supportsDirectPlay != true { _ = playSession }
    }

    @MainActor
    func remove(_ id: String) {
        waiting.removeAll { $0.item.id == id }
        session.getAllTasks { tasks in tasks.filter { $0.taskDescription == id }.forEach { $0.cancel() } }
        if let record = record(for: id) {
            try? FileManager.default.removeItem(at: fileURL(record))
            try? FileManager.default.removeItem(at: Self.directory.appendingPathComponent(record.posterName))
        }
        records.removeAll { $0.id == id }
        save()
    }

    @MainActor
    func savePosition(_ id: String, seconds: Double) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].positionSeconds = seconds
        save()
    }

    /// Room left for downloads after the system's own needs.
    private static let keepFree: Int64 = 1_000_000_000

    private static func freeSpace() -> Int64? {
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) { try? data.write(to: indexURL, options: .atomic) }
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription else { return }
        let fraction = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        DispatchQueue.main.async {
            guard let index = self.records.firstIndex(where: { $0.id == id }) else { return }
            // A converted file has no length until it's done, so the bar only moves when one is given.
            if fraction > 0 { self.records[index].progress = fraction }
            self.records[index].bytes = totalBytesWritten
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let destination = Self.directory.appendingPathComponent("\(id).mp4")
        var ok = (200..<300).contains(status)
        var reason: String? = ok ? nil : "The server answered HTTP \(status)."
        if ok {
            try? FileManager.default.removeItem(at: destination)
            do { try FileManager.default.moveItem(at: location, to: destination) } catch {
                ok = false
                reason = "Couldn't save the file: \(error.localizedDescription)"
            }
        }
        print("[Downloads] finished \(id): HTTP \(status) \(reason ?? "ok")")
        let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? nil
        DispatchQueue.main.async {
            guard let index = self.records.firstIndex(where: { $0.id == id }) else { return }
            self.records[index].state = ok ? .done : .failed
            self.records[index].reason = reason
            defer { self.pump() }
            if ok { self.records[index].progress = 1; self.records[index].bytes = size ?? self.records[index].bytes }
            self.save()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = task.taskDescription else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let nsError = error as NSError
        let reason = nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC)
            ? "The device ran out of space. Free some up or pick a smaller quality."
            : "\(error.localizedDescription)\(status.map { " (HTTP \($0))" } ?? "")"
        print("[Downloads] error \(id): \(error) status \(status.map(String.init) ?? "none")")
        DispatchQueue.main.async {
            guard let index = self.records.firstIndex(where: { $0.id == id }), self.records[index].state == .downloading else { return }
            self.records[index].state = .failed
            self.records[index].reason = reason
            self.save()
            self.pump()
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.backgroundCompletion?()
            self.backgroundCompletion = nil
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        DownloadManager.shared.backgroundCompletion = completionHandler
    }
}
