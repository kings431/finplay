import AVKit
import SwiftUI

/// The video itself, drawn by an AVPlayerLayer so picture in picture works.
private struct PlayerLayerView: UIViewRepresentable {
    let session: PlayerSession

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.backgroundColor = .black
        view.playerLayer.player = session.player
        view.playerLayer.videoGravity = .resizeAspect
        session.attach(layer: view.playerLayer)
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {}
}

/// The video drawn by libmpv, for the files AVPlayer can't open.
private struct MPVLayerView: UIViewRepresentable {
    let session: PlayerSession

    final class Host: UIView {
        var video: CALayer?
        override func layoutSubviews() {
            super.layoutSubviews()
            video?.frame = bounds
        }
    }

    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.video = session.mpv.layer
        view.layer.addSublayer(session.mpv.layer)
        return view
    }

    func updateUIView(_ view: Host, context: Context) {}
}

/// The AirPlay button.
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = UIColor(Theme.accent)
        picker.prioritizesVideoDevices = true
        return picker
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

struct PlayerScreen: View {
    let session: PlayerSession
    @Environment(AppModel.self) private var model
    @State private var controls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var scrub: Double?
    @State private var casting = false
    @State private var preview: UIImage?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if session.engine == .mpv { MPVLayerView(session: session).ignoresSafeArea().allowsHitTesting(false) } else { PlayerLayerView(session: session).ignoresSafeArea().allowsHitTesting(false) }

            // One layer takes both gestures: a single tap shows or hides the controls, a double tap
            // on either half seeks. (Separate layers let the double-tap zones swallow single taps.)
            HStack(spacing: 0) {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(count: 2) { if !session.isLive { session.skip(-10); wake() } }
                    .onTapGesture { toggleControls() }
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(count: 2) { if !session.isLive { session.skip(10); wake() } }
                    .onTapGesture { toggleControls() }
            }

            if session.buffering && session.error == nil { ProgressView().controlSize(.large).tint(.white) }

            if let error = session.error {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                    Text(error).multilineTextAlignment(.center)
                    Button("Close") { close() }.buttonStyle(.borderedProminent)
                }
                .padding(30)
            } else {
                overlay
                    .opacity(controls ? 1 : 0)
                    .allowsHitTesting(controls)
                    .animation(.easeOut(duration: 0.2), value: controls)
                prompts
            }
        }
        .statusBarHidden(!controls)
        .persistentSystemOverlays(.hidden)
        .onAppear { wake() }
        .onChange(of: session.isPlaying) { _, playing in if playing { wake() } else { hideTask?.cancel(); controls = true } }
        .onDisappear { hideTask?.cancel() }
        .sheet(isPresented: $casting, onDismiss: { wake() }) { CastSheet(session: session) { casting = false } }
    }

    // MARK: Controls

    private var overlay: some View {
        VStack(spacing: 0) {
            top
            Spacer()
            center
            Spacer()
            bottom
        }
        .padding(.horizontal, 12)
        .background(
            LinearGradient(stops: [.init(color: .black.opacity(0.7), location: 0), .init(color: .clear, location: 0.3), .init(color: .clear, location: 0.65), .init(color: .black.opacity(0.75), location: 1)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
    }

    /// A frosted glass circle for a control floating over the picture.
    private func glassButton(_ symbol: String, size: CGFloat = 46, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.4, weight: .semibold)).frame(width: size, height: size)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.22), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var top: some View {
        HStack(spacing: 10) {
            Button { close() } label: {
                HStack(spacing: 6) { Image(systemName: "chevron.left").font(.system(size: 15, weight: .bold)); Text("Back").font(.subheadline.weight(.semibold)) }
                    .padding(.horizontal, 16).frame(height: 46)
                    .background(.ultraThinMaterial, in: Capsule()).overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 1))
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
            if !session.note.isEmpty { Text(session.note).font(.footnote).foregroundStyle(.white.opacity(0.75)) }
            glassButton("airplayvideo") { casting = true; hideTask?.cancel() }
            if session.canPictureInPicture && session.engine == .av { glassButton("pip.enter") { session.togglePictureInPicture(); wake() } }
            optionsMenu
        }
        .foregroundStyle(.white)
    }

    private var center: some View {
        HStack(spacing: 28) {
            if !session.isLive { glassButton("gobackward.10", size: 58) { session.skip(-10); wake() } }
            Button { session.togglePlay(); wake() } label: {
                Image(systemName: session.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 34)).foregroundStyle(.black)
                    .frame(width: 84, height: 84).background(.white, in: Circle()).shadow(color: .black.opacity(0.35), radius: 14, y: 6)
            }
            .buttonStyle(.plain)
            if !session.isLive { glassButton("goforward.30", size: 58) { session.skip(30); wake() } }
        }
        .foregroundStyle(.white)
    }

    /// Title, timeline and times in one rounded glass panel.
    private var bottom: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.isLive ? session.item.name : (session.item.seriesName ?? session.item.name)).font(.headline).lineLimit(1)
                if session.isLive, let program = session.nowAiring {
                    Text(program.name).font(.footnote).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                } else if session.item.isEpisode {
                    Text([session.item.episodeCode, session.item.name].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
            }
            if session.isLive {
                liveBar
            } else {
                Scrubber(
                    fraction: (scrub ?? session.position) / max(session.duration, 1),
                    chapters: session.segments.compactMap { segment -> Double? in
                        guard let start = segment.startTicks, start > 0 else { return nil }
                        return Double(start) / 10_000_000 / max(session.duration, 1)
                    },
                    onBegin: { session.beginScrub(); hideTask?.cancel() },
                    onChange: { fraction in
                        let seconds = fraction * session.duration
                        scrub = seconds
                        previewFrame(at: seconds)
                    },
                    onEnd: { session.endScrub(at: scrub ?? session.position); scrub = nil; wake() }
                )
                .frame(height: 30)
                .overlay(alignment: .top) { scrubPreview }
                HStack {
                    Text(Format.clock(scrub ?? session.position)).padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Theme.accent, in: Capsule()).foregroundStyle(Theme.accentFg)
                    Spacer()
                    Text("-" + Format.clock(max(0, session.duration - (scrub ?? session.position)))).foregroundStyle(.white.opacity(0.75))
                }
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(.white.opacity(0.2), lineWidth: 1))
        .padding(.bottom, 6)
        .foregroundStyle(.white)
    }

    private var liveBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("LIVE").font(.caption.weight(.heavy)).padding(.horizontal, 7).padding(.vertical, 2).background(.red, in: RoundedRectangle(cornerRadius: 4))
                if let program = session.nowAiring {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text("\(Format.time(program.startDate)) – \(Format.time(program.endDate)) · \(program.timeLeft(at: context.date))").font(.footnote).foregroundStyle(.white.opacity(0.85))
                    }
                }
                Spacer()
            }
            if let program = session.nowAiring { TimelineView(.periodic(from: .now, by: 30)) { context in ProgressBar(value: program.progress(at: context.date)) } }
        }
    }

    private var optionsMenu: some View {
        Menu {
            if let source = session.source {
                if source.audioStreams.count > 1 {
                    Menu("Audio") {
                        ForEach(source.audioStreams, id: \.index) { stream in
                            Button { Task { await session.switchStreams(audio: stream.index) } } label: {
                                Label(stream.displayTitle ?? stream.title ?? stream.language ?? "Track \(stream.index)", systemImage: session.audioIndex == stream.index ? "checkmark" : "")
                            }
                        }
                    }
                }
                if !session.isLive {
                    Menu("Subtitles") {
                        Button { Task { await session.switchStreams(subtitle: -1) } } label: { Label("Off", systemImage: (session.subtitleIndex ?? -1) < 0 ? "checkmark" : "") }
                        ForEach(source.subtitleStreams, id: \.index) { stream in
                            Button { Task { await session.switchStreams(subtitle: stream.index) } } label: {
                                Label(stream.displayTitle ?? stream.title ?? stream.language ?? "Track \(stream.index)", systemImage: session.subtitleIndex == stream.index ? "checkmark" : "")
                            }
                        }
                    }
                }
            }
            if !session.isLocal { Menu("Quality") {
                ForEach([(120, "Maximum"), (40, "40 Mbps"), (20, "20 Mbps"), (12, "12 Mbps"), (8, "8 Mbps"), (4, "4 Mbps (data saver)")], id: \.0) { option in
                    Button { Task { await session.switchStreams(maxBitrate: option.0 * 1_000_000) } } label: {
                        Label(option.1, systemImage: session.maxBitrate == option.0 * 1_000_000 ? "checkmark" : "")
                    }
                }
            } }
            if !session.isLive {
                Menu("Speed") {
                    ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                        Button { session.setSpeed(rate) } label: { Label(rate == 1 ? "Normal" : "\(rate.formatted())×", systemImage: session.speed == rate ? "checkmark" : "") }
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold)).frame(width: 46, height: 46)
                .background(.ultraThinMaterial, in: Circle()).overlay(Circle().stroke(.white.opacity(0.22), lineWidth: 1))
        }
    }

    /// Skip intro and next episode, shown above the controls.
    private var prompts: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                if session.showsNext, let next = session.next {
                    Button { session.playNext() } label: {
                        Label("Next · \(next.name)", systemImage: "forward.end.fill").font(.subheadline.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 10)
                            .background(.white, in: Capsule()).foregroundStyle(.black)
                    }
                } else if let segment = session.activeSegment {
                    Button { session.skipSegment() } label: {
                        Text(segment.type == "Outro" ? "Skip credits" : segment.type == "Recap" ? "Skip recap" : segment.type == "Preview" ? "Skip preview" : "Skip intro")
                            .font(.subheadline.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 10)
                            .background(.white, in: Capsule()).foregroundStyle(.black)
                    }
                }
            }
            .padding(.trailing, 20)
            .padding(.bottom, controls ? 120 : 30)
        }
        .animation(.easeOut(duration: 0.2), value: controls)
    }

    // MARK: Behaviour

    /// The frame under the thumb, hovering over the slider while scrubbing.
    @ViewBuilder
    private var scrubPreview: some View {
        if let scrub, let tp = session.trickplay {
            GeometryReader { proxy in
                let width: CGFloat = 170, height = width / tp.aspect
                let x = min(max(width / 2, proxy.size.width * CGFloat(scrub / max(session.duration, 1))), proxy.size.width - width / 2)
                VStack(spacing: 4) {
                    Group { if let preview { Image(uiImage: preview).resizable().scaledToFill() } else { Color.black.opacity(0.5) } }
                        .frame(width: width, height: height).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(.white.opacity(0.6), lineWidth: 1))
                    Text(Format.clock(scrub)).font(.footnote.weight(.semibold)).monospacedDigit()
                }
                .position(x: x, y: -height / 2 - 14)
            }
            .allowsHitTesting(false)
        }
    }

    private func previewFrame(at seconds: Double) {
        guard let tp = session.trickplay else { return }
        Task { @MainActor in if let image = await tp.frame(at: seconds) { preview = image } }
    }

    private func toggleControls() {
        controls.toggle()
        if controls { wake() }
    }

    private func wake() {
        controls = true
        hideTask?.cancel()
        guard session.isPlaying, scrub == nil else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, session.isPlaying { controls = false }
        }
    }

    private func close() {
        Task { await session.closeStream() }
    }
}


/// Where to send what's playing: AirPlay speakers and TVs, or another Jellyfin app signed in as you.
private struct CastSheet: View {
    let session: PlayerSession
    let done: () -> Void
    @Environment(AppModel.self) private var model
    @State private var devices: [RemoteSession] = []
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            List {
                if session.engine == .av {
                    Section { HStack { Text("AirPlay"); Spacer(); RoutePicker().frame(width: 40, height: 40) } } footer: { Text("Streams this video to an Apple TV or AirPlay speaker.") }
                }
                Section("Other Jellyfin apps") {
                    if !loaded { HStack { ProgressView(); Text("Looking for devices…").foregroundStyle(Theme.muted) } }
                    else if devices.isEmpty { Text("No other devices are signed in as you.").foregroundStyle(Theme.muted) }
                    ForEach(devices) { device in
                        let ready = device.supportsRemoteControl == true
                        Button { send(to: device) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.deviceName ?? "Unknown device")
                                Text(ready ? (device.client ?? "") : "Not accepting remote control right now").font(.caption).foregroundStyle(Theme.muted)
                            }
                        }
                        .disabled(!ready)
                    }
                }
            }
            .navigationTitle("Play on")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { done() } } }
        }
        .presentationDetents([.medium])
        .task { devices = (try? await model.client?.mySessions()) ?? []; loaded = true }
    }

    private func send(to device: RemoteSession) {
        let item = session.item, at = session.isLive ? 0 : session.position
        model.remote.choose(device)
        done()
        Task { @MainActor in
            try? await model.remote.play(item, startTicks: Int64(at * 10_000_000))
            model.say("Playing on \(device.deviceName ?? "that device")")
            await session.closeStream()
        }
    }
}


/// A thin progress line that swells under your finger, with a handle only while dragging.
private struct Scrubber: View {
    let fraction: Double
    var chapters: [Double] = []
    let onBegin: () -> Void
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let clamped = min(max(fraction, 0), 1)
            let height: CGFloat = dragging ? 10 : 4
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.28)).frame(height: height)
                Capsule().fill(.white).frame(width: max(height, width * clamped), height: height)
                ForEach(chapters.filter { $0 > 0.01 && $0 < 0.99 }, id: \.self) { mark in
                    Rectangle().fill(.black.opacity(0.55)).frame(width: 2, height: height).offset(x: width * mark - 1)
                }
                Circle().fill(.white).frame(width: dragging ? 22 : 0, height: dragging ? 22 : 0)
                    .shadow(color: .black.opacity(0.4), radius: 4)
                    .offset(x: width * clamped - (dragging ? 11 : 0))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !dragging { dragging = true; onBegin() }
                        onChange(min(max(value.location.x / max(width, 1), 0), 1))
                    }
                    .onEnded { _ in dragging = false; onEnd() }
            )
            .animation(.easeOut(duration: 0.15), value: dragging)
        }
    }
}
