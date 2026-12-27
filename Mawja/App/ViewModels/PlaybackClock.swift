import Combine
import MawjaMedia
import QuartzCore
import UIKit

/// Fast-changing playback state, kept apart from EditorModel so that only the playhead, the time
/// label and the meters redraw at display rate.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published private(set) var frame = 0
    @Published private(set) var levels = PlaybackEngine.Levels()
    /// Latched for two seconds after the mix ran into the safety limiter.
    @Published private(set) var clipping = false

    /// Called on every display refresh while running.
    var onTick: (() -> Void)?
    private var link: CADisplayLink?
    private var clipUntil: CFTimeInterval = 0

    func start() {
        guard link == nil else { return }
        let proxy = DisplayLinkProxy { [weak self] in self?.onTick?() }
        let l = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.fire))
        l.add(to: .main, forMode: .common)
        link = l
    }

    func stop() {
        link?.invalidate()
        link = nil
        levels = PlaybackEngine.Levels()
        clipping = false
    }

    func set(frame: Int) { if frame != self.frame { self.frame = frame } }

    /// Fast attack, smooth fall, like a hardware meter.
    func feed(_ new: PlaybackEngine.Levels) {
        let fall: Float = 0.88
        var v = PlaybackEngine.Levels()
        v.peakL = max(new.peakL, levels.peakL * fall)
        v.peakR = max(new.peakR, levels.peakR * fall)
        v.rmsL = max(new.rmsL, levels.rmsL * fall)
        v.rmsR = max(new.rmsR, levels.rmsR * fall)
        levels = v
        let now = CACurrentMediaTime()
        if new.clipped { clipUntil = now + 2 }
        let hot = now < clipUntil
        if hot != clipping { clipping = hot }
    }
}

/// CADisplayLink retains its target; the proxy keeps that from becoming a cycle.
private final class DisplayLinkProxy: NSObject {
    private let action: @MainActor () -> Void
    init(_ action: @escaping @MainActor () -> Void) { self.action = action }
    @objc @MainActor func fire() { action() }
}
