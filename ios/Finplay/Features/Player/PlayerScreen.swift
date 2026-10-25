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

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if session.engine == .mpv { MPVLayerView(session: session).ignoresSafeArea() } else { PlayerLayerView(session: session).ignoresSafeArea() }

            Color.clear.contentShape(Rectangle())
                .onTapGesture { toggleControls() }
            if !session.isLive {
                HStack(spacing: 0) {
                    Color.clear.contentShape(Rectangle()).onTapGesture(count: 2) { session.skip(-10); wake() }
                    Color.clear.contentShape(Rectangle()).onTapGesture(count: 2) { session.skip(10); wake() }
                }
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

    private var top: some View {
        HStack(spacing: 14) {
            Button { close() } label: { Image(systemName: "chevron.down").font(.title3.weight(.semibold)).frame(width: 44, height: 44) }
            VStack(alignment: .leading, spacing: 2) {
                Text(session.isLive ? session.item.name : (session.item.seriesName ?? session.item.name)).font(.headline).lineLimit(1)
                if session.isLive, let program = session.nowAiring {
                    Text(program.name).font(.footnote).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                } else if session.item.isEpisode {
                    Text([session.item.episodeCode, session.item.name].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
            }
            Spacer()
            if !session.note.isEmpty { Text(session.note).font(.footnote).foregroundStyle(.white.opacity(0.75)) }
            RoutePicker().frame(width: 40, height: 40)
            if session.canPictureInPicture && session.engine == .av {
                Button { session.togglePictureInPicture(); wake() } label: { Image(systemName: "pip.enter").font(.title3).frame(width: 40, height: 40) }
            }
            optionsMenu
        }
        .foregroundStyle(.white)
    }

    private var center: some View {
        HStack(spacing: 44) {
            if !session.isLive {
                Button { session.skip(-10); wake() } label: { Image(systemName: "gobackward.10").font(.system(size: 34)) }
            }
            Button { session.togglePlay(); wake() } label: {
                Image(systemName: session.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 52)).frame(width: 80, height: 80)
            }
            if !session.isLive {
                Button { session.skip(30); wake() } label: { Image(systemName: "goforward.30").font(.system(size: 34)) }
            }
        }
        .foregroundStyle(.white)
    }

    private var bottom: some View {
        VStack(spacing: 6) {
            if session.isLive {
                liveBar
            } else {
                Slider(
                    value: Binding(get: { scrub ?? session.position }, set: { scrub = $0 }),
                    in: 0...max(session.duration, 1),
                    onEditingChanged: { editing in
                        if editing { session.beginScrub(); hideTask?.cancel() } else { session.endScrub(at: scrub ?? session.position); scrub = nil; wake() }
                    }
                )
                .tint(.white)
                HStack {
                    Text(Format.clock(scrub ?? session.position)).monospacedDigit()
                    Spacer()
                    Text("-" + Format.clock(max(0, session.duration - (scrub ?? session.position)))).monospacedDigit()
                }
                .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.85))
            }
        }
        .padding(.bottom, 8)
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
            Image(systemName: "ellipsis.circle").font(.title3).frame(width: 40, height: 40)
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
