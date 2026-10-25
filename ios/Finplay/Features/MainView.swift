import SwiftUI

/// The places you can go. On an iPhone they're tabs; on an iPad, a sidebar.
enum Destination: Hashable, CaseIterable, Identifiable {
    case home, library, liveTV, search, playlists, downloads, playOn, together, settings
    var id: Self { self }

    var title: String {
        switch self {
        case .home: "Home"
        case .library: "Library"
        case .liveTV: "Live TV"
        case .search: "Search"
        case .playlists: "Playlists"
        case .downloads: "Downloads"
        case .playOn: "Play on"
        case .together: "Watch together"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .library: "square.grid.2x2.fill"
        case .liveTV: "tv.fill"
        case .search: "magnifyingglass"
        case .playlists: "music.note.list"
        case .downloads: "arrow.down.circle.fill"
        case .playOn: "airplayvideo"
        case .together: "person.2.fill"
        case .settings: "gearshape.fill"
        }
    }
}

struct MainView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selection: Destination = .home

    var body: some View {
        Group {
            TabLayout(selection: $selection)
        }
        .overlay(alignment: .bottom) { MiniPlayerBar() }
    }
}

private struct TabLayout: View {
    @Binding var selection: Destination
    @Environment(\.horizontalSizeClass) private var sizeClass

    private static let tabs: [Destination] = [.home, .library, .liveTV, .search]

    var body: some View {
        TabView(selection: $selection) {
            ForEach(Self.tabs, id: \.self) { destination in
                NavigationStack { DestinationView(destination: destination) }
                    .tabItem { Label(destination.title, systemImage: destination.symbol) }
                    .tag(destination)
                    .toolbar(sizeClass == .regular ? .hidden : .automatic, for: .tabBar)
            }
            NavigationStack { MoreView() }
                .tabItem { Label("More", systemImage: "ellipsis") }
                .tag(Destination.settings)
                .toolbar(sizeClass == .regular ? .hidden : .automatic, for: .tabBar)
        }
        // iPadOS puts its tab bar at the top; the iPad uses the same bar along the bottom as the iPhone.
        .safeAreaInset(edge: .bottom, spacing: 0) { if sizeClass == .regular { FloatingTabBar(selection: $selection) } }
    }
}

/// The iPhone's bottom tab bar, for the iPad.
private struct FloatingTabBar: View {
    @Binding var selection: Destination

    var body: some View {
        HStack(spacing: 0) {
            ForEach([Destination.home, .library, .liveTV, .search, .settings], id: \.self) { destination in
                let on = selection == destination
                Button { selection = destination } label: {
                    VStack(spacing: 3) {
                        Image(systemName: destination == .settings ? "ellipsis" : destination.symbol).font(.system(size: 22, weight: .semibold)).frame(height: 26)
                        Text(destination == .settings ? "More" : destination.title).font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(on ? Theme.accent : Theme.muted)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background(on ? Theme.surfaceStrong : .clear, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .frame(maxWidth: 560)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
        .padding(.bottom, 8)
    }
}

private struct SidebarLayout: View {
    @Binding var selection: Destination
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<Destination?>(get: { selection }, set: { if let value = $0 { selection = value } })) {
                Section {
                    ForEach([Destination.home, .library, .liveTV, .search], id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                Section("You") {
                    ForEach([Destination.playlists, .downloads, .playOn, .together, .settings], id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
            }
            .navigationTitle("Finplay")
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 280)
        } detail: {
            NavigationStack { DestinationView(destination: selection) }
                .id(selection)
        }
    }
}

struct DestinationView: View {
    let destination: Destination

    var body: some View {
        Group {
            switch destination {
            case .home: HomeView()
            case .library: LibraryListView()
            case .liveTV: LiveTVView()
            case .search: SearchView()
            case .playlists: PlaylistsView()
            case .downloads: DownloadsView()
            case .playOn: PlayOnView()
            case .together: TogetherView()
            case .settings: SettingsView()
            }
        }
        .finplayDestinations()
    }
}

private struct MoreView: View {
    var body: some View {
        List {
            ForEach([Destination.playlists, .downloads, .playOn, .together, .settings], id: \.self) { destination in
                NavigationLink { DestinationView(destination: destination) } label: { Label(destination.title, systemImage: destination.symbol) }
            }
        }
        .navigationTitle("More")
        .scrollContentBackground(.hidden).listRowBackground(RowBackground())
        .screenBackground()
    }
}

extension View {
    /// Teaches a navigation stack where every `Route` goes.
    func finplayDestinations() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .item(let item): DetailView(item: item)
            case .library(let library): LibraryView(library: library)
            case .person(let name, let id): PersonView(name: name, id: id)
            case .playlist(let playlist): PlaylistView(playlist: playlist)
            case .genre(let libraryId, let name, let types): GenreView(libraryId: libraryId, name: name, types: types)
            }
        }
    }
}
