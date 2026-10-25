import UIKit

/// Preview frames for scrubbing, cut from Jellyfin's trickplay tile sheets.
final class Trickplay {
    private let client: JellyfinClient
    private let itemId: String
    private let sourceId: String
    private let info: TrickplayInfo
    private var sheets: [Int: UIImage] = [:]
    private var loading: [Int: Task<UIImage?, Never>] = [:]

    /// Nil when the server has no trickplay images for this title.
    init?(client: JellyfinClient, item: Item, sourceId: String) {
        let byWidth = item.trickplay?[sourceId] ?? item.trickplay?.values.first
        let options = (byWidth ?? [:]).values.filter { $0.thumbnailCount > 0 && $0.interval > 0 && $0.tileWidth > 0 && $0.tileHeight > 0 }.sorted { $0.width < $1.width }
        guard let info = options.first(where: { $0.width >= 320 }) ?? options.last else { return nil }
        self.client = client
        self.itemId = item.id
        self.sourceId = sourceId
        self.info = info
    }

    var aspect: CGFloat { CGFloat(info.width) / CGFloat(max(1, info.height)) }

    func frame(at seconds: Double) async -> UIImage? {
        let thumb = min(info.thumbnailCount - 1, max(0, Int(seconds * 1000) / info.interval))
        let perSheet = info.tileWidth * info.tileHeight
        let index = thumb / perSheet, slot = thumb % perSheet
        guard let sheet = await sheet(index), let cg = sheet.cgImage else { return nil }
        let scale = CGFloat(cg.width) / CGFloat(info.width * info.tileWidth)
        let rect = CGRect(x: CGFloat(slot % info.tileWidth * info.width) * scale, y: CGFloat(slot / info.tileWidth * info.height) * scale, width: CGFloat(info.width) * scale, height: CGFloat(info.height) * scale)
        return cg.cropping(to: rect).map { UIImage(cgImage: $0) }
    }

    private func sheet(_ index: Int) async -> UIImage? {
        if let cached = sheets[index] { return cached }
        if let running = loading[index] { return await running.value }
        let task = Task<UIImage?, Never> { [client, itemId, sourceId, info] in
            var components = URLComponents(string: "\(client.server)/Videos/\(itemId)/Trickplay/\(info.width)/\(index).jpg")
            components?.queryItems = [URLQueryItem(name: "MediaSourceId", value: sourceId), URLQueryItem(name: "ApiKey", value: client.account.token)]
            guard let url = components?.url, let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
            return UIImage(data: data)
        }
        loading[index] = task
        let image = await task.value
        loading[index] = nil
        if let image { sheets[index] = image }
        return image
    }
}
