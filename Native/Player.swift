import AVFoundation
import AVKit
import SwiftUI

final class Zoom: NSObject, NSWindowDelegate {
    static let shared = Zoom()
    private var window: NSWindow?
    private let sc = NSScrollView()
    private var original = NSSize.zero
    @objc func fit() {
        sc.magnification = min(sc.contentSize.width / original.width, sc.contentSize.height / original.height)
    }
    @objc func full() { sc.magnification = 1 }
    @objc func larger() { sc.magnification = min(sc.maxMagnification, sc.magnification * 1.25) }
    @objc func smaller() { sc.magnification = max(sc.minMagnification, sc.magnification / 1.25) }
    func windowWillClose(_ notification: Notification) {
        sc.documentView = nil
        window = nil
    }
    func open(_ pic: Picture) {
        window?.close()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 940, height: 675),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        window.title = "完整配图    " + pic.dim
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 940, height: 675))
        window.contentView = root
        let bar = NSStackView(frame: NSRect(x: 14, y: 636, width: 480, height: 32))
        bar.autoresizingMask = [.minYMargin]
        for (label, fn) in [
            ("适合窗口", #selector(fit)), ("原始尺寸", #selector(full)), ("−", #selector(smaller)),
            ("+", #selector(larger)),
        ] {
            bar.addArrangedSubview(NSButton(title: label, target: self, action: fn))
        }
        root.addSubview(bar)
        sc.frame = NSRect(x: 0, y: 0, width: 940, height: 630)
        sc.hasVerticalScroller = true
        sc.hasHorizontalScroller = true
        sc.allowsMagnification = true
        sc.minMagnification = 0.025
        sc.maxMagnification = 8
        sc.autoresizingMask = [.width, .height]
        root.addSubview(sc)
        if let image = NSImage(contentsOf: pic.url) {
            original = image.size
            let v = NSImageView(frame: NSRect(origin: .zero, size: original))
            v.image = image
            v.imageScaling = .scaleProportionallyUpOrDown
            sc.documentView = v
            fit()
        }
        window.center()
        if let sheet = NSApp.keyWindow, sheet.sheetParent != nil {
            sheet.addChildWindow(window, ordered: .above)
        }
        window.makeKeyAndOrderFront(nil)
    }
}
func showPicture(_ pic: Picture) { Zoom.shared.open(pic) }
func captureImage(_ url: URL, _ time: Double, _ token: Token) throws -> Picture {
    try token.test()
    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    gen.appliesPreferredTrackTransform = true
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    if let cg = try? gen.copyCGImage(at: CMTime(seconds: time, preferredTimescale: 60000), actualTime: nil) {
        let rep = NSBitmapImageRep(cgImage: cg)
        if let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.96]) {
            return try Picture.temporary(data)
        }
    }
    let raw = try run(
        tool("ffmpeg"),
        [
            "-v", "error", "-nostdin", "-ss", String(time), "-protocol_whitelist", "file,pipe", "-i",
            url.path, "-map", "0:V:0", "-frames:v", "1", "-q:v", "2", "-f", "image2pipe", "-c:v", "mjpeg",
            "pipe:1",
        ], token: token)
    return try Picture.temporary(raw)
}
func proxy(_ url: URL, _ sec: Double, _ token: Token) throws -> URL {
    let f = runDir.file(UUID().uuidString + ".mp4")
    do {
        _ = try run(
            tool("ffmpeg"),
            [
                "-v", "error", "-nostdin", "-ss", String(sec), "-protocol_whitelist", "file,pipe", "-i",
                url.path, "-t", "24", "-map", "0:V:0", "-map", "0:a:0?", "-vf", "scale='min(1280,iw)':-2",
                "-c:v", "libx264", "-threads", "3", "-pix_fmt", "yuv420p", "-preset", "ultrafast", "-crf",
                "20", "-c:a", "aac", "-movflags", "+faststart", f.path,
            ], limit: 80, token: token)
        try token.test()
        return f
    } catch {
        try? fm.removeItem(at: f)
        throw error
    }
}
final class Playback: ObservableObject {
    @Published var active = false
    @Published var loading = false
    @Published var fallback = false
    @Published var position = 0.0
    @Published var error = ""
    @Published var playing = false
    @Published var muted = true
    @Published var drag: Double?
    private(set) var film: Film?
    let player = AVPlayer()
    private var watch: NSKeyValueObservation?, tick: Any?, end: Any?, temp: URL?, base = 0.0
    private var token = Token()
    var current: Double { max(0, player.currentTime().seconds) + base }
    var duration: Double { max(0.001, film?.info.seconds ?? 0) }
    func stop() {
        token.cancel()
        if let tick { player.removeTimeObserver(tick) }
        if let end { NotificationCenter.default.removeObserver(end) }
        watch = nil
        tick = nil
        end = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let temp { try? fm.removeItem(at: temp) }
        temp = nil
        film = nil
        drag = nil
        active = false
        playing = false
        loading = false
        position = 0
        fallback = false
        error = ""
        base = 0
        muted = true
    }
    func play(_ row: Film) {
        stop()
        film = row
        active = true
        loading = true
        token = Token()
        player.isMuted = true
        let url = row.file
        let t = token
        Task { @MainActor in
            let asset = AVURLAsset(url: url)
            let ok = (try? await asset.load(.isPlayable)) ?? false
            let video = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            guard !t.stopped else { return }
            if ok && !video.isEmpty && !["wmv", "avi", "mkv", "flv", "ts", "rmvb"].contains(url.ext) {
                self.attach(AVPlayerItem(asset: asset), t)
            } else {
                self.convert(0)
            }
        }
    }
    func attach(_ item: AVPlayerItem, _ t: Token) {
        player.replaceCurrentItem(with: item)
        watch = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, !t.stopped else { return }
                if item.status == .failed {
                    if self.fallback {
                        self.error = "无法播放此格式"
                        self.loading = false
                    } else {
                        self.convert(self.position)
                    }
                } else if item.status == .readyToPlay {
                    self.loading = false
                    self.player.play()
                    self.playing = true
                }
            }
        }
        tick = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] _ in
            guard let self, !t.stopped else { return }
            if abs(self.current - self.position) > 0.12 { self.position = self.current }
            if self.playing != (self.player.rate != 0) { self.playing = self.player.rate != 0 }
        }
        end = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            guard let self, !t.stopped else { return }
            if self.fallback && self.base + 24 < self.duration - 0.15 {
                self.convert(self.base + 24)
            } else {
                self.playing = false
            }
        }
    }
    func convert(_ seconds: Double) {
        guard let row = film else { return }
        let wasMuted = muted
        stop()
        token = Token()
        let t = token
        film = row
        active = true
        loading = true
        fallback = true
        muted = wasMuted
        player.isMuted = wasMuted
        base = max(0, min(seconds, duration - 0.2))
        position = base
        let s = base
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try proxy(row.file, s, t) }
            DispatchQueue.main.async {
                if t.stopped {
                    if case .success(let u) = result { try? fm.removeItem(at: u) }
                    return
                }
                switch result {
                case .success(let u):
                    self.temp = u
                    self.attach(AVPlayerItem(url: u), t)
                case .failure(let e):
                    self.loading = false
                    self.error = "兼容预览失败 · " + e.localizedDescription
                }
            }
        }
    }
    func seek(_ time: Double) {
        let s = max(0, min(time, duration - 0.05))
        if fallback && (s < base || s >= base + 24) {
            convert(s)
            return
        }
        player.seek(
            to: CMTime(seconds: s - base, preferredTimescale: 60000), toleranceBefore: .zero,
            toleranceAfter: .zero)
        position = s
    }
    func toggle() {
        if player.rate != 0 {
            player.pause()
            playing = false
        } else {
            if current >= duration - 0.08 { seek(0) }
            player.play()
            playing = true
        }
    }
    func shoot(_ callback: @escaping (Picture, Double) -> Void) {
        guard let row = film, !loading else { return }
        player.pause()
        playing = false
        let t = token
        let s = min(current, duration - 0.02)
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try captureImage(row.file, max(0, s), t) }
            DispatchQueue.main.async {
                guard !t.stopped else { return }
                self.loading = false
                switch result {
                case .success(let pic): callback(pic, s)
                case .failure(let e): self.error = "截帧失败 · " + e.localizedDescription
                }
            }
        }
    }
}
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .none
        v.videoGravity = .resizeAspect
        v.allowsPictureInPicturePlayback = false
        return v
    }
    func updateNSView(_ view: AVPlayerView, context: Context) { view.player = player }
}
struct PlayerPane: View {
    @ObservedObject var media: Playback
    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Color.black
                PlayerView(player: media.player)
                if media.loading {
                    ProgressView(media.fallback ? "FFmpeg 正在准备兼容预览…" : "读取画面…").padding().background(
                        .regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                if !media.error.isEmpty { Text(media.error).foregroundStyle(.white).padding() }
            }.clipShape(RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle()).onTapGesture(count: 2) {
                NSApp.keyWindow?.toggleFullScreen(nil)
            }
            if media.fallback {
                Text("FFmpeg 兼容预览  ·  每次解码 24 秒，可拖动到任意位置").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button {
                    media.seek(media.position - 10)
                } label: {
                    Image(systemName: "gobackward.10")
                }
                Button {
                    media.toggle()
                } label: {
                    Image(systemName: media.playing ? "pause.fill" : "play.fill").frame(width: 14)
                }
                Button {
                    media.seek(media.position + 10)
                } label: {
                    Image(systemName: "goforward.10")
                }
                Slider(
                    value: Binding(get: { media.drag ?? media.position }, set: { media.drag = $0 }),
                    in: 0...media.duration,
                    onEditingChanged: { on in
                        if !on, let d = media.drag {
                            media.seek(d)
                            media.drag = nil
                        }
                    })
                Text(clock(media.drag ?? media.position) + " / " + clock(media.duration)).font(
                    .caption.monospacedDigit())
                Button {
                    media.muted.toggle()
                    media.player.isMuted = media.muted
                } label: {
                    Image(systemName: media.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }
            }.buttonStyle(.plain).disabled(media.loading)
        }
    }
}
