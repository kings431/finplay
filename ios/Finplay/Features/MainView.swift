import SwiftUI

/// The places you can go. Four tabs and search along the bottom; the rest from the buttons up top.
enum Destination: Hashable, CaseIterable, Identifiable {
    case home, library, liveTV, favorites, search, playlists, downloads, playOn, together, dashboard, settings
    var id: Self { self }

    var title: String {
        switch self {
        case .home: "Home"
        case .library: "Library"
        case .liveTV: "Live TV"
        case .favorites: "Favorites"
        case .search: "Search"
        case .playlists: "Playlists"
        case .downloads: "Downloads"
        case .playOn: "Play on"
        case .together: "Watch together"
        case .dashboard: "Dashboard"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .library: "square.stack.fill"
        case .liveTV: "tv.fill"
        case .favorites: "heart.fill"
        case .search: "magnifyingglass"
        case .playlists: "music.note.list"
        case .downloads: "arrow.down.circle"
        case .playOn: "airplayvideo"
        case .together: "person.2.fill"
        case .dashboard: "chart.bar.xaxis"
        case .settings: "gearshape"
        }
    }
}

struct MainView: View {
    @State private var selection: Destination = .home
    @State private var paths: [Destination: NavigationPath] = [:]
    @State private var keyboardUp = false

    var body: some View {
        TabView(selection: $selection) {
            ForEach([Destination.home, .library, .liveTV, .favorites, .search], id: \.self) { destination in
                NavigationStack(path: Binding(get: { paths[destination] ?? NavigationPath() }, set: { paths[destination] = $0 })) { DestinationView(destination: destination, chrome: true) }
                    .tag(destination)
                    .toolbar(.hidden, for: .tabBar)
            }
        }
        .overlay(alignment: .bottom) {
            // Hidden while the keyboard is up, so it never rides above it.
            if !keyboardUp { FloatingTabBar(selection: $selection) { paths[$0] = NavigationPath() }.transition(.opacity) }
        }
        .ignoresSafeArea(.keyboard)
        .animation(.easeOut(duration: 0.2), value: keyboardUp)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        .overlay(alignment: .bottom) { MiniPlayerBar() }
    }
}

/// Four tabs in one glass capsule and search in a circle beside it, on every device.
private struct FloatingTabBar: View {
    @Binding var selection: Destination
    /// Called when the tab already showing is tapped again, to return it to its first page.
    let reselect: (Destination) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass

    private func choose(_ destination: Destination) {
        if selection == destination {
            withAnimation { reselect(destination) }
            NotificationCenter.default.post(name: .scrollToTop, object: destination)
        } else { selection = destination }
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach([Destination.home, .library, .liveTV, .favorites], id: \.self) { destination in
                    let on = selection == destination
                    Button { choose(destination) } label: {
                        VStack(spacing: 3) {
                            Image(systemName: destination.symbol).font(.system(size: 21, weight: .semibold)).frame(height: 25)
                            Text(destination.title).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(on ? Theme.accent : Theme.muted)
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                        .background(on ? AnyShapeStyle(.white.opacity(0.16)) : AnyShapeStyle(Color.clear), in: Capsule()).overlay(Capsule().stroke(.white.opacity(on ? 0.22 : 0), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(5)
            .glassCapsule()
            Button { choose(.search) } label: {
                Image(systemName: "magnifyingglass").font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(selection == .search ? Theme.accent : Theme.text)
                    .frame(width: 62, height: 62)
                    .glassCircle()
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: sizeClass == .regular ? 620 : .infinity)
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
    }
}

extension View {
    /// Liquid Glass on iOS 26, frosted material with a bright edge before that.
    @ViewBuilder
    func glassCapsule() -> some View {
        if #available(iOS 26.0, *) { glassEffect(.regular.interactive(), in: Capsule()) }
        else { background(.ultraThinMaterial, in: Capsule()).overlay(Capsule().stroke(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 1)).shadow(color: .black.opacity(0.25), radius: 16, y: 6) }
    }

    @ViewBuilder
    func glassCircle() -> some View {
        if #available(iOS 26.0, *) { glassEffect(.regular.interactive(), in: Circle()) }
        else { background(.ultraThinMaterial, in: Circle()).overlay(Circle().stroke(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 1)).shadow(color: .black.opacity(0.25), radius: 16, y: 6) }
    }
}

struct DestinationView: View {
    /// Room left under a page so its last row scrolls clear of the floating tab bar.
    static let barClearance: CGFloat = 84
    let destination: Destination
    var chrome = false
    @Environment(AppModel.self) private var model
    @State private var playOnOpen = false

    var body: some View {
        Group {
            switch destination {
            case .home: HomeView()
            case .library: LibraryListView()
            case .liveTV: LiveTVView()
            case .favorites: FavoritesView()
            case .search: SearchView()
            case .playlists: PlaylistsView()
            case .downloads: DownloadsView()
            case .playOn: PlayOnView()
            case .together: TogetherView()
            case .dashboard: DashboardView()
            case .settings: SettingsView()
            }
        }
        .safeAreaPadding(.bottom, Self.barClearance)
        .toolbar { if chrome { chromeButtons } }
        .sheet(isPresented: $playOnOpen) {
            NavigationStack {
                PlayOnView()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { playOnOpen = false } } }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .finplayDestinations()
    }

    /// Downloads at the top left; casting, the dashboard and settings at the top right.
    @ToolbarContentBuilder
    private var chromeButtons: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            NavigationLink(value: Route.page(.downloads)) { Image(systemName: Destination.downloads.symbol) }
                .accessibilityLabel("Downloads")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { playOnOpen = true } label: {
                Image(systemName: "airplayvideo").foregroundStyle(model.remote.target == nil ? Theme.text : Theme.accent)
            }
            .accessibilityLabel("Play on")
            if model.isAdmin {
                NavigationLink(value: Route.page(.dashboard)) { Image(systemName: Destination.dashboard.symbol) }
                    .accessibilityLabel("Dashboard")
            }
            NavigationLink(value: Route.page(.settings)) { Image(systemName: Destination.settings.symbol) }
                .accessibilityLabel("Settings")
        }
    }
}

struct FavoritesView: View {
    var body: some View {
        BrowseGrid(title: "Favorites", base: .init(types: "Movie,Series,Episode,BoxSet", sortBy: "SortName", filters: "IsFavorite"), showsFilters: false)
    }
}

extension View {
    /// Teaches a navigation stack where every `Route` goes.
    func finplayDestinations() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .item(let item): DetailView(item: item).safeAreaPadding(.bottom, DestinationView.barClearance)
            case .library(let library): LibraryView(library: library).safeAreaPadding(.bottom, DestinationView.barClearance)
            case .person(let name, let id): PersonView(name: name, id: id).safeAreaPadding(.bottom, DestinationView.barClearance)
            case .playlist(let playlist): PlaylistView(playlist: playlist).safeAreaPadding(.bottom, DestinationView.barClearance)
            case .genre(let libraryId, let name, let types): GenreView(libraryId: libraryId, name: name, types: types).safeAreaPadding(.bottom, DestinationView.barClearance)
            case .page(let destination): DestinationView(destination: destination)
            }
        }
    }
}

extension Notification.Name { static let scrollToTop = Notification.Name("finplay.scrollToTop") }
