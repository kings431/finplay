import SwiftUI

/// Where a tap takes you inside a navigation stack.
enum Route: Hashable {
    case item(Item)
    case library(Item)
    case person(name: String, id: String?)
    case playlist(Item)
    case genre(libraryId: String?, name: String, types: String)
    case page(Destination)
}

/// Artwork over a steady colour, so a slow or missing image never leaves a hole.
struct RemoteImage: View {
    let url: URL?
    let name: String
    var contentMode: ContentMode = .fill

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.tile(name))
            if let url {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(contentMode: contentMode)
                    } else {
                        Color.clear
                    }
                }
            }
        }
        .clipped()
    }
}

struct ProgressBar: View {
    var value: Double
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.28))
                Capsule().fill(Theme.accent).frame(width: proxy.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: 4)
    }
}

private struct WatchedBadge: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Theme.accentFg)
            .frame(width: 20, height: 20)
            .background(Theme.accent, in: Circle())
    }
}

struct PosterCard: View {
    @Environment(AppModel.self) private var model
    let item: Item
    var width: CGFloat = 128
    var subtitle: String?

    var body: some View {
        NavigationLink(value: Route.item(item)) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottom) {
                    RemoteImage(url: model.client?.posterURL(item, maxWidth: Int(width * 3)), name: item.seriesName ?? item.name)
                        .frame(width: width, height: width * 1.5)
                    if item.canResume { ProgressBar(value: item.progress).padding(8) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if item.isPlayed && !item.isEpisode { WatchedBadge().padding(6) }
                    else if let count = item.userData?.unplayedItemCount, count > 0, item.type == "Series" {
                        Text("\(count)").font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2).foregroundStyle(Theme.accentFg).background(Theme.accent, in: Capsule()).padding(6)
                    }
                }
                Text(item.isEpisode ? (item.seriesName ?? item.name) : item.name).font(.footnote.weight(.medium)).foregroundStyle(Theme.text).lineLimit(1)
                if let subtitle = subtitle ?? (item.isEpisode ? item.episodeCode : item.productionYear.map(String.init)) {
                    Text(subtitle).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            .frame(width: width, alignment: .leading)
        }
        .buttonStyle(.plain)
        .itemMenu(item)
    }
}

struct WideCard: View {
    @Environment(AppModel.self) private var model
    let item: Item
    var width: CGFloat = 250
    var detail: String?

    var body: some View {
        NavigationLink(value: Route.item(item)) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottom) {
                    RemoteImage(url: model.client?.thumbURL(item, maxWidth: Int(width * 3)), name: item.seriesName ?? item.name)
                        .frame(width: width, height: width * 9 / 16)
                    if item.canResume { ProgressBar(value: item.progress).padding(8) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topTrailing) { if item.isPlayed { WatchedBadge().padding(6) } }
                Text(item.seriesName ?? item.name).font(.footnote.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(detail ?? wideSubtitle).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
        }
        .buttonStyle(.plain)
        .itemMenu(item)
    }

    private var wideSubtitle: String {
        if item.isEpisode { return [item.episodeCode, item.name].filter { !$0.isEmpty }.joined(separator: " · ") }
        return item.productionYear.map(String.init) ?? ""
    }
}

struct RankCard: View {
    @Environment(AppModel.self) private var model
    let item: Item
    let rank: Int
    var width: CGFloat = 118

    var body: some View {
        NavigationLink(value: Route.item(item)) {
            HStack(alignment: .bottom, spacing: -28) {
                Text("\(rank)")
                    .font(.system(size: 120, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white.opacity(0.18))
                    .fixedSize()
                    .offset(y: 16)
                RemoteImage(url: model.client?.primaryURL(item, maxWidth: Int(width * 3)), name: item.name)
                    .frame(width: width, height: width * 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .buttonStyle(.plain)
        .itemMenu(item)
    }
}

/// A titled shelf that scrolls sideways.
struct Shelf<Content: View>: View {
    let title: String
    var subtitle: String?
    var action: Route?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title3.weight(.bold))
                    if let subtitle { Text(subtitle).font(.footnote).foregroundStyle(Theme.muted) }
                }
                Spacer()
                if let action {
                    NavigationLink(value: action) { Text("See all").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent) }
                }
            }
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) { content }
                    .padding(.horizontal, 16)
            }
        }
    }
}

struct Pill: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Theme.surfaceStrong, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct ErrorNote: View {
    let message: String
    var retry: (() -> Void)?
    var body: some View {
        VStack(spacing: 10) {
            Text(message).font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            if let retry { Button("Try again", action: retry).buttonStyle(.bordered) }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}
