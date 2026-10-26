import CryptoKit
import SwiftUI
import UIKit

/// Decoded images in memory and the original bytes on disk, so artwork shows at once on a second
/// visit and never flashes while a list scrolls. (AsyncImage keeps neither.)
final class ImageStore: @unchecked Sendable {
    static let shared = ImageStore()

    private let memory = NSCache<NSURL, UIImage>()
    private let directory: URL
    private var running: [URL: Task<UIImage?, Never>] = [:]
    private let lock = NSLock()

    private init() {
        memory.totalCostLimit = 160 * 1024 * 1024
        directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func cached(_ url: URL) -> UIImage? { memory.object(forKey: url as NSURL) }

    func image(_ url: URL) async -> UIImage? {
        if let hit = cached(url) { return hit }
        lock.lock()
        if let task = running[url] { lock.unlock(); return await task.value }
        let task = Task<UIImage?, Never> { [directory] in
            let file = directory.appendingPathComponent(Self.name(url))
            var data = try? Data(contentsOf: file)
            if data == nil, let (fetched, response) = try? await URLSession.shared.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200 {
                data = fetched
                try? fetched.write(to: file, options: .atomic)
            }
            guard let data, let decoded = UIImage(data: data) else { return nil }
            // Decode now, off the main thread, so scrolling never pays for it.
            let ready = decoded.preparingForDisplay() ?? decoded
            self.memory.setObject(ready, forKey: url as NSURL, cost: Int(ready.size.width * ready.size.height * 4))
            return ready
        }
        running[url] = task
        lock.unlock()
        let result = await task.value
        lock.lock(); running[url] = nil; lock.unlock()
        return result
    }

    func prefetch(_ urls: [URL?]) { for url in urls.compactMap({ $0 }) { Task.detached(priority: .utility) { _ = await ImageStore.shared.image(url) } } }

    func clear() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private static func name(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// An image from `ImageStore`: instant when cached, a gentle fade when it arrives.
struct CachedImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    init(url: URL?, contentMode: ContentMode = .fill) {
        self.url = url
        self.contentMode = contentMode
        _image = State(initialValue: url.flatMap { ImageStore.shared.cached($0) })
    }

    var body: some View {
        ZStack {
            if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode).transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.25), value: image == nil)
        .task(id: url) {
            guard let url else { image = nil; return }
            if let hit = ImageStore.shared.cached(url) { image = hit; return }
            image = await ImageStore.shared.image(url)
        }
    }
}
