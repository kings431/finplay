import SwiftUI

struct PlayOnView: View {
    @Environment(AppModel.self) private var model
    @State private var devices: [RemoteSession] = []
    @State private var loaded = false
    @State private var failed = false

    var body: some View {
        List {
            Section {
                Button { model.remote.choose(nil) } label: {
                    HStack {
                        Label("This \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")", systemImage: UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone")
                        Spacer()
                        if model.remote.target == nil { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                    }
                }
            } footer: { Text("Other Jellyfin apps signed in as you. Pick one to send titles to it and control it from here.") }

            Section("Other devices") {
                if failed { Text("Couldn't reach the server.").foregroundStyle(Theme.muted) }
                else if !loaded { HStack { ProgressView(); Text("Looking for devices…").foregroundStyle(Theme.muted) } }
                else if devices.isEmpty { Text("No other devices. Open Jellyfin or Finplay on your TV, phone or computer with this account.").font(.footnote).foregroundStyle(Theme.muted) }
                ForEach(devices) { device in
                    let ready = device.supportsRemoteControl == true
                    Button { model.remote.choose(device) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.deviceName ?? "Unknown device")
                                Text(ready ? [device.client, device.nowPlayingItem?.name].compactMap { $0 }.joined(separator: " · ") : "\(device.client ?? "This app") isn't accepting remote control right now")
                                    .font(.caption).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            if model.remote.target?.deviceId == device.deviceId { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                        }
                    }
                    .disabled(!ready)
                    .opacity(ready ? 1 : 0.55)
                }
            }
        }
        .scrollContentBackground(.hidden).listRowBackground(RowBackground())
        .navigationTitle("Play on")
        .screenBackground()
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let client = model.client else { return }
        do { devices = try await client.mySessions(); failed = false } catch { failed = true }
        loaded = true
    }
}

/// Controls for the device titles are being sent to, floating above the tab bar.
struct MiniPlayerBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if let device = model.remote.target {
            let item = model.remote.nowPlaying
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.tile(item?.name ?? device.deviceName ?? "tv"))
                        if let item, let url = model.client?.thumbURL(item, maxWidth: 200) { AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.clear } }
                        else { Image(systemName: "airplayvideo").foregroundStyle(.white.opacity(0.8)) }
                    }
                    .frame(width: 56, height: 40).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.map { $0.seriesName ?? $0.name } ?? "Casting to \(device.deviceName ?? "device")").font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(item != nil ? "on \(device.deviceName ?? "device")" : "Pick something to play").font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if item != nil {
                        Button { model.remote.playPause() } label: { Image(systemName: model.remote.paused ? "play.fill" : "pause.fill").frame(width: 38, height: 38) }
                        Button { model.remote.stop() } label: { Image(systemName: "stop.fill").frame(width: 38, height: 38) }
                    }
                    Button { model.remote.choose(nil) } label: { Image(systemName: "xmark").font(.footnote.weight(.bold)).frame(width: 30, height: 38) }
                }
                if let item, item.seconds > 0 {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in ProgressBar(value: model.remote.position / item.seconds) }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
            .padding(.horizontal, 12)
            .padding(.bottom, sizeClass == .regular ? 84 : 84)
        }
    }
}

struct TogetherView: View {
    @Environment(AppModel.self) private var model
    @State private var rooms: [SyncGroup] = []
    @State private var loaded = false
    @State private var name = ""

    var body: some View {
        let sync = model.sync
        List {
            if let group = sync.group {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.groupName).font(.title3.weight(.bold))
                        Text(sync.state.isEmpty ? "Waiting" : sync.state).font(.footnote).foregroundStyle(Theme.muted)
                        if let people = group.participants, !people.isEmpty { Text(people.joined(separator: ", ")).font(.footnote) }
                    }
                    Button("Leave room", role: .destructive) { Task { await sync.leave() } }
                } footer: { Text("Start a movie or episode from its page and it plays for everyone in the room. Pausing, playing and seeking stay in step.") }
            } else {
                Section("Join a room") {
                    if loaded && rooms.isEmpty { Text("No rooms yet. Start one below.").font(.footnote).foregroundStyle(Theme.muted) }
                    ForEach(rooms) { room in
                        Button { Task { await sync.join(room.groupId) } } label: {
                            HStack { VStack(alignment: .leading) { Text(room.groupName); Text((room.participants ?? []).joined(separator: ", ")).font(.caption).foregroundStyle(Theme.muted) }; Spacer(); Text("Join").foregroundStyle(Theme.accent) }
                        }
                    }
                }
                Section("Start a room") {
                    TextField("Room name", text: $name)
                    Button("Create room") { Task { await sync.create(name: name); name = "" } }
                }
            }
            if !sync.error.isEmpty { Section { Text(sync.error).font(.footnote).foregroundStyle(.red) } }
            if !sync.notice.isEmpty { Section { Text(sync.notice).font(.footnote).foregroundStyle(Theme.muted) } }
        }
        .scrollContentBackground(.hidden).listRowBackground(RowBackground())
        .navigationTitle("Watch together")
        .screenBackground()
        .task { await refresh() }
        .refreshable { await refresh() }
    }

    private func refresh() async {
        rooms = await model.sync.groups()
        loaded = true
    }
}
