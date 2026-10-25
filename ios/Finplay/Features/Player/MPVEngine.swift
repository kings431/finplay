import Foundation
import Libmpv
import UIKit

/// CAMetalLayer with the two workarounds mpv's MoltenVK output needs.
final class MPVMetalLayer: CAMetalLayer {
    // MoltenVK sets the drawable size to 1x1 to finish a presentation; ignore that.
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if Int(newValue.width) > 1 && Int(newValue.height) > 1 { super.drawableSize = newValue } }
    }

    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread { super.wantsExtendedDynamicRangeContent = newValue }
            else { DispatchQueue.main.sync { super.wantsExtendedDynamicRangeContent = newValue } }
        }
    }
}

/// libmpv, the same player the desktop app uses, for the files AVPlayer can't open as stored
/// (MKV, AVI, DTS, TrueHD, picture subtitles and live MPEG-TS). Direct play, no server transcode.
final class MPVEngine: NSObject {
    struct Track { var type: String; var id: Int; var language: String?; var title: String?; var selected: Bool }

    let layer = MPVMetalLayer()
    private var mpv: OpaquePointer?
    private let queue = DispatchQueue(label: "finplay.mpv", qos: .userInitiated)

    // State, reported on the main queue.
    var onPosition: (Double) -> Void = { _ in }
    var onDuration: (Double) -> Void = { _ in }
    var onPause: (Bool) -> Void = { _ in }
    var onBuffering: (Bool) -> Void = { _ in }
    var onLoaded: () -> Void = {}
    var onEnd: (_ failed: String?) -> Void = { _ in }

    private(set) var started = false

    override init() {
        super.init()
        layer.contentsScale = UIScreen.main.nativeScale
        layer.framebufferOnly = true
        layer.backgroundColor = UIColor.black.cgColor
    }

    deinit { shutdown() }

    // MARK: Lifecycle

    private func start() {
        guard mpv == nil else { return }
        guard let handle = mpv_create() else { return }
        mpv = handle
        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &wid)
        option("vo", "gpu-next")
        option("gpu-api", "vulkan")
        option("gpu-context", "moltenvk")
        option("hwdec", "videotoolbox")
        option("video-rotate", "no")
        option("ytdl", "no")
        option("keep-open", "no")
        option("idle", "yes")
        option("sub-auto", "no")
        option("cache", "yes")
        option("demuxer-max-bytes", "96MiB")
        option("demuxer-readahead-secs", "30")
        option("network-timeout", "30")
        option("force-seekable", "yes")
        option("audio-display", "no")
        option("subs-fallback", "no")
        guard mpv_initialize(handle) >= 0 else { mpv = nil; return }
        for (name, format) in [("time-pos", MPV_FORMAT_DOUBLE), ("duration", MPV_FORMAT_DOUBLE), ("pause", MPV_FORMAT_FLAG), ("paused-for-cache", MPV_FORMAT_FLAG), ("core-idle", MPV_FORMAT_FLAG)] {
            mpv_observe_property(handle, 0, name, format)
        }
        mpv_set_wakeup_callback(handle, { context in
            guard let context else { return }
            Unmanaged<MPVEngine>.fromOpaque(context).takeUnretainedValue().readEvents()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    func shutdown() {
        guard let handle = mpv else { return }
        mpv = nil
        mpv_set_wakeup_callback(handle, nil, nil)
        mpv_terminate_destroy(handle)
    }

    private func option(_ name: String, _ value: String) { if let mpv { mpv_set_option_string(mpv, name, value) } }

    // MARK: Playing

    func load(_ url: URL, at seconds: Double, headers: [String], paused: Bool, speed: Float, audio: Int?, subtitle: Int?, externalSubtitles: [URL]) {
        start()
        guard let mpv else { return }
        started = true
        if !headers.isEmpty { mpv_set_property_string(mpv, "http-header-fields", headers.joined(separator: ",")) }
        mpv_set_property_string(mpv, "start", seconds > 1 ? String(seconds) : "0")
        mpv_set_property_string(mpv, "pause", paused ? "yes" : "no")
        mpv_set_property_string(mpv, "speed", String(speed))
        mpv_set_property_string(mpv, "aid", audio.map(String.init) ?? "auto")
        mpv_set_property_string(mpv, "sid", subtitle.map(String.init) ?? "no")
        command(["loadfile", url.absoluteString, "replace"])
        for sub in externalSubtitles { command(["sub-add", sub.absoluteString, "auto"]) }
    }

    func stop() {
        guard mpv != nil else { return }
        command(["stop"])
    }

    func setPaused(_ paused: Bool) { if let mpv { mpv_set_property_string(mpv, "pause", paused ? "yes" : "no") } }
    func setSpeed(_ speed: Float) { if let mpv { mpv_set_property_string(mpv, "speed", String(speed)) } }
    func seek(to seconds: Double) { command(["seek", String(seconds), "absolute+exact"]) }
    func setAudio(_ id: Int?) { if let mpv { mpv_set_property_string(mpv, "aid", id.map(String.init) ?? "auto") } }
    func setSubtitle(_ id: Int?) { if let mpv { mpv_set_property_string(mpv, "sid", id.map(String.init) ?? "no") } }
    func setVideoEnabled(_ on: Bool) { if let mpv { mpv_set_property_string(mpv, "vid", on ? "auto" : "no") } }

    var tracks: [Track] {
        guard let mpv, let count = string("track-list/count").flatMap(Int.init) else { return [] }
        return (0..<count).compactMap { index in
            guard let type = string("track-list/\(index)/type"), let id = string("track-list/\(index)/id").flatMap(Int.init) else { return nil }
            return Track(type: type, id: id, language: string("track-list/\(index)/lang"), title: string("track-list/\(index)/title"), selected: string("track-list/\(index)/selected") == "yes")
        }
    }

    private func string(_ name: String) -> String? {
        guard let mpv, let raw = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(raw) }
        return String(cString: raw)
    }

    private func command(_ args: [String]) {
        guard let mpv else { return }
        var cargs: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) } + [nil]
        defer { for pointer in cargs { if let pointer { free(UnsafeMutablePointer(mutating: pointer)) } } }
        mpv_command(mpv, &cargs)
    }

    // MARK: Events

    private func readEvents() {
        queue.async { [weak self] in
            guard let self else { return }
            while let handle = self.mpv {
                guard let event = mpv_wait_event(handle, 0), event.pointee.event_id != MPV_EVENT_NONE else { break }
                switch event.pointee.event_id {
                case MPV_EVENT_PROPERTY_CHANGE:
                    guard let data = event.pointee.data else { continue }
                    let property = data.assumingMemoryBound(to: mpv_event_property.self).pointee
                    let name = String(cString: property.name)
                    guard let value = property.data else { continue }
                    switch (name, property.format) {
                    case ("time-pos", MPV_FORMAT_DOUBLE): let v = value.assumingMemoryBound(to: Double.self).pointee; DispatchQueue.main.async { self.onPosition(v) }
                    case ("duration", MPV_FORMAT_DOUBLE): let v = value.assumingMemoryBound(to: Double.self).pointee; DispatchQueue.main.async { self.onDuration(v) }
                    case ("pause", MPV_FORMAT_FLAG): let v = value.assumingMemoryBound(to: Int32.self).pointee != 0; DispatchQueue.main.async { self.onPause(v) }
                    case ("paused-for-cache", MPV_FORMAT_FLAG): let v = value.assumingMemoryBound(to: Int32.self).pointee != 0; DispatchQueue.main.async { self.onBuffering(v) }
                    default: break
                    }
                case MPV_EVENT_FILE_LOADED:
                    DispatchQueue.main.async { self.onLoaded() }
                case MPV_EVENT_END_FILE:
                    guard let data = event.pointee.data else { continue }
                    let end = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                    if end.reason == MPV_END_FILE_REASON_EOF {
                        DispatchQueue.main.async { self.onEnd(nil) }
                    } else if end.reason == MPV_END_FILE_REASON_ERROR {
                        let message = String(cString: mpv_error_string(end.error))
                        DispatchQueue.main.async { self.onEnd(message) }
                    }
                default: break
                }
            }
        }
    }
}
