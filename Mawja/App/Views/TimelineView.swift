import MawjaCore
import SwiftUI
import UIKit

struct TimelineView: UIViewRepresentable {
    @ObservedObject var model: EditorModel
    /// Passed as a value so the timeline follows playback.
    @ObservedObject var clock: PlaybackClock

    func makeUIView(context: Context) -> TimelineUIView { TimelineUIView(model: model) }

    func updateUIView(_ view: TimelineUIView, context: Context) { view.sync() }
}

/// Timeline with a fixed centre playhead: the content scrolls underneath it. Only the visible part
/// is drawn, so the length of a project has no influence on memory or speed.
final class TimelineUIView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private enum Edge { case start, end }
    private static let ruler: CGFloat = 26
    private static let rowHeight: CGFloat = 74
    private static let rowGap: CGFloat = 8
    private static let handleWidth: CGFloat = 16

    private let model: EditorModel
    private let scroll = UIScrollView()
    private let canvas = TimelineCanvas()
    private var programmatic = false
    private var snapped: Int?

    // Gesture state
    private var trimming: (id: UUID, edge: Edge, origin: Int)?
    private var moving: (id: UUID, grab: Int)?
    private var pinchBase = 60.0
    private var edgeScroll: CADisplayLink?
    private var movePoint = CGPoint.zero

    private lazy var trimPan: UIPanGestureRecognizer = UIPanGestureRecognizer(target: self, action: #selector(trimGesture(_:)))
    private lazy var hold: UILongPressGestureRecognizer = UILongPressGestureRecognizer(target: self, action: #selector(moveGesture(_:)))

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        // Time runs left to right in every language, as in all audio software.
        semanticContentAttribute = .forceLeftToRight
        clipsToBounds = true
        canvas.isOpaque = false
        canvas.isUserInteractionEnabled = false
        canvas.contentMode = .redraw
        canvas.owner = self
        addSubview(canvas)

        scroll.delegate = self
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.isDirectionalLockEnabled = true
        scroll.decelerationRate = .fast
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.semanticContentAttribute = .forceLeftToRight
        addSubview(scroll)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapGesture(_:)))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinchGesture(_:)))
        hold.minimumPressDuration = 0.28
        trimPan.delegate = self
        hold.delegate = self
        trimPan.maximumNumberOfTouches = 1
        [tap, pinch, hold, trimPan].forEach(scroll.addGestureRecognizer)
        scroll.panGestureRecognizer.require(toFail: trimPan)

        isAccessibilityElement = true
        accessibilityIdentifier = "timeline"
        accessibilityTraits = .adjustable
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var accessibilityLabel: String? { get { L("Timeline") } set {} }
    override var accessibilityValue: String? { get { TimeText.precise(model.clock.frame) } set {} }
    override func accessibilityIncrement() { model.seek(to: model.clock.frame + projectSampleRate) }
    override func accessibilityDecrement() { model.seek(to: model.clock.frame - projectSampleRate) }

    override func layoutSubviews() {
        super.layoutSubviews()
        canvas.frame = bounds
        scroll.frame = bounds
        sync()
    }

    // MARK: Geometry

    private var pps: CGFloat { CGFloat(model.project.pixelsPerSecond) }
    private func points(_ frames: Int) -> CGFloat { CGFloat(frames) / CGFloat(projectSampleRate) * pps }
    private func frames(_ points: CGFloat) -> Int { Int(points / pps * CGFloat(projectSampleRate)) }
    fileprivate func x(_ frame: Int) -> CGFloat { points(frame) - scroll.contentOffset.x + bounds.width / 2 }
    private func frame(atX x: CGFloat) -> Int { frames(x + scroll.contentOffset.x - bounds.width / 2) }
    fileprivate func rowTop(_ i: Int) -> CGFloat { Self.ruler + 6 + CGFloat(i) * (Self.rowHeight + Self.rowGap) - scroll.contentOffset.y }
    private func row(atY y: CGFloat) -> Int { Int(floor((y + scroll.contentOffset.y - Self.ruler - 6) / (Self.rowHeight + Self.rowGap))) }

    fileprivate func rect(_ clip: Clip, row: Int) -> CGRect {
        CGRect(x: x(clip.start), y: rowTop(row), width: max(points(clip.length), 3), height: Self.rowHeight)
    }

    private func clip(at p: CGPoint) -> Clip? {
        let r = row(atY: p.y)
        guard p.y > Self.ruler, model.project.tracks.indices.contains(r) else { return nil }
        return model.project.tracks[r].clips.first { rect($0, row: r).insetBy(dx: -4, dy: 0).contains(p) }
    }

    // MARK: Sync with the model

    func sync() {
        guard bounds.width > 0 else { return }
        let rows = CGFloat(model.project.tracks.count)
        let size = CGSize(width: points(model.duration) + bounds.width,
                          height: Self.ruler + 12 + rows * (Self.rowHeight + Self.rowGap))
        programmatic = true
        if scroll.contentSize != size { scroll.contentSize = size }
        if !(scroll.isTracking || scroll.isDecelerating), moving == nil, trimming == nil {
            let target = points(model.clock.frame)
            if abs(scroll.contentOffset.x - target) > 0.1 { scroll.contentOffset.x = target }
            let maxY = max(0, size.height - bounds.height)
            if scroll.contentOffset.y > maxY { scroll.contentOffset.y = maxY }
        }
        programmatic = false
        canvas.setNeedsDisplay()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { model.pause() }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        canvas.setNeedsDisplay()
        guard !programmatic, scrollView.isTracking || scrollView.isDecelerating, model.recording == nil else { return }
        model.seek(to: frames(scrollView.contentOffset.x))
    }

    // MARK: Gestures

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard model.recording == nil else { return false }
        if g === trimPan { return handle(at: startPoint(trimPan)) != nil }
        if g === hold { return clip(at: hold.location(in: self)) != nil }
        return true
    }

    /// Where the finger went down, before the recognizer's movement threshold.
    private func startPoint(_ g: UIPanGestureRecognizer) -> CGPoint {
        let p = g.location(in: self), t = g.translation(in: self)
        return CGPoint(x: p.x - t.x, y: p.y - t.y)
    }

    private func handle(at p: CGPoint) -> (id: UUID, edge: Edge)? {
        guard let clip = model.selectedClip, let at = model.project.locate(clip.id) else { return nil }
        let r = rect(clip, row: at.track)
        guard p.y >= r.minY - 6, p.y <= r.maxY + 6 else { return nil }
        // Handles sit outside the clip and can be grabbed a little beyond their drawn size.
        if p.x >= r.minX - Self.handleWidth - 12, p.x <= r.minX + min(10, r.width / 3) { return (clip.id, .start) }
        if p.x <= r.maxX + Self.handleWidth + 12, p.x >= r.maxX - min(10, r.width / 3) { return (clip.id, .end) }
        return nil
    }

    @objc private func tapGesture(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        guard p.y > Self.ruler else { return }
        if let c = clip(at: p) { model.select(clip: c.id); return }
        let r = row(atY: p.y)
        if model.project.tracks.indices.contains(r) { model.selectedTrackID = model.project.tracks[r].id }
        if !model.selectingMultiple { model.select(clip: nil) }
    }

    @objc private func pinchGesture(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            model.pause()
            pinchBase = model.project.pixelsPerSecond
            scroll.isScrollEnabled = false
        case .changed:
            model.setZoom(pinchBase * Double(g.scale))
            sync()
        default:
            scroll.isScrollEnabled = true
        }
    }

    /// Attracts a position to clip edges and the playhead within 10 points.
    private func snap(_ candidates: [Int], excluding id: UUID) -> (offset: Int, target: Int)? {
        let reach = frames(10)
        let all = model.project.snapPoints(excluding: id) + [model.clock.frame]
        var best: (offset: Int, target: Int)?
        for c in candidates {
            for s in all where abs(s - c) <= reach && abs(s - c) < abs(best?.offset ?? Int.max) { best = (s - c, s) }
        }
        return best
    }

    private func announceSnap(_ target: Int?) {
        if let target, target != snapped { Haptics.tick() }
        snapped = target
    }

    @objc private func trimGesture(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            guard let h = handle(at: startPoint(g)), let c = model.project.clip(h.id) else { return }
            model.pause()
            trimming = (h.id, h.edge, h.edge == .start ? c.start : c.end)
        case .changed:
            guard let t = trimming else { return }
            var target = t.origin + frames(g.translation(in: self).x)
            let s = snap([target], excluding: t.id)
            target += s?.offset ?? 0
            announceSnap(s?.target)
            model.liveEditFromBase { p in
                if t.edge == .start { p.trimStart(t.id, to: target) } else { p.trimEnd(t.id, to: target) }
            }
            sync()
        default:
            trimming = nil
            announceSnap(nil)
            model.commitLive()
        }
    }

    @objc private func moveGesture(_ g: UILongPressGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            guard let c = clip(at: p) else { return }
            model.pause()
            if model.selection != [c.id] { model.selection = [c.id] }
            moving = (c.id, frame(atX: p.x) - c.start)
            movePoint = p
            scroll.isScrollEnabled = false
            Haptics.thump()
            let link = CADisplayLink(target: self, selector: #selector(autoScrollTick))
            link.add(to: .main, forMode: .common)
            edgeScroll = link
        case .changed:
            movePoint = p
            applyMove()
        default:
            edgeScroll?.invalidate()
            edgeScroll = nil
            moving = nil
            scroll.isScrollEnabled = true
            announceSnap(nil)
            model.commitLive()
            // The view may have been scrolled while dragging; keep playhead and view together.
            model.seek(to: frames(scroll.contentOffset.x))
        }
        canvas.setNeedsDisplay()
    }

    private func applyMove() {
        guard let m = moving, let c = model.project.clip(m.id) else { return }
        var start = max(0, frame(atX: movePoint.x) - m.grab)
        let s = snap([start, start + c.length], excluding: m.id)
        start = max(0, start + (s?.offset ?? 0))
        announceSnap(s?.target)
        let wanted = max(0, row(atY: movePoint.y))
        model.liveEditFromBase { p in
            // Dragging below the last track opens a new one.
            var row = min(wanted, p.tracks.count)
            if row == p.tracks.count { row = p.addTrack() }
            p.move(m.id, toTrack: row, start: start)
        }
        sync()
    }

    /// Scrolls when a dragged clip is held near the screen edge.
    @objc private func autoScrollTick() {
        guard moving != nil else { return }
        let zone: CGFloat = 44
        var dx: CGFloat = 0
        if movePoint.x < zone { dx = -(zone - movePoint.x) / 5 } else if movePoint.x > bounds.width - zone { dx = (movePoint.x - bounds.width + zone) / 5 }
        guard dx != 0 else { return }
        programmatic = true
        scroll.contentOffset.x = max(0, scroll.contentOffset.x + dx)
        programmatic = false
        applyMove()
    }

    // MARK: Drawing

    fileprivate func draw(in ctx: CGContext, size: CGSize) {
        let p = model.project
        for i in 0..<p.tracks.count { drawTrack(p.tracks[i], i, ctx, size) }
        drawRuler(ctx, size)
        if let snapped {
            ctx.setFillColor(UIColor(Theme.accent).withAlphaComponent(0.8).cgColor)
            ctx.fill(CGRect(x: x(snapped) - 0.5, y: Self.ruler, width: 1, height: size.height - Self.ruler))
        }
        // Playhead
        let cx = size.width / 2
        ctx.setFillColor((model.recording == nil ? UIColor.white : UIColor(Theme.record)).cgColor)
        ctx.fill(CGRect(x: cx - 1, y: Self.ruler - 6, width: 2, height: size.height - Self.ruler + 6))
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: cx - 6, y: Self.ruler - 10, width: 12, height: 8), cornerRadius: 3).cgPath)
        ctx.fillPath()
    }

    private func drawRuler(_ ctx: CGContext, _ size: CGSize) {
        ctx.setFillColor(UIColor(Theme.background).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: Self.ruler))
        let steps: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
        let step = steps.first { CGFloat($0) * pps >= 64 } ?? 3600
        let minor = step / 5
        let first = max(0, Int((Double(frame(atX: 0)) / Double(projectSampleRate) / minor).rounded(.down)))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: UIColor(white: 0.6, alpha: 1),
        ]
        var i = first
        while true {
            let t = Double(i) * minor
            let px = x(Int(t * Double(projectSampleRate)))
            if px > size.width + 40 { break }
            let major = i % 5 == 0
            ctx.setFillColor(UIColor(white: major ? 0.5 : 0.28, alpha: 1).cgColor)
            ctx.fill(CGRect(x: px, y: Self.ruler - (major ? 8 : 4), width: 1, height: major ? 8 : 4))
            if major {
                let s = Int(t)
                var label = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
                if step < 1 { label += String(format: ".%d", Int((t * 10).rounded()) % 10) }
                (label as NSString).draw(at: CGPoint(x: px + 3, y: 3), withAttributes: attributes)
            }
            i += 1
        }
    }

    private func drawTrack(_ track: Track, _ index: Int, _ ctx: CGContext, _ size: CGSize) {
        let top = rowTop(index)
        guard top < size.height, top + Self.rowHeight > 0 else { return }
        let selected = track.id == model.selectedTrackID
        let lane = CGRect(x: 0, y: top, width: size.width, height: Self.rowHeight)
        ctx.setFillColor(UIColor(Theme.surface).withAlphaComponent(selected ? 0.95 : 0.5).cgColor)
        ctx.fill(lane)
        let soloActive = model.project.tracks.contains { $0.isSolo }
        let silent = track.isMuted || (soloActive && !track.isSolo)
        let color = silent ? UIColor(white: 0.45, alpha: 1) : Theme.trackColor(index)
        for c in track.clips {
            let r = rect(c, row: index)
            if r.maxX < -30 { continue }
            if r.minX > size.width + 30 { break }
            drawClip(c, r, color, track, ctx, size)
        }
        if let rec = model.recording, rec.track == index { drawRecording(rec, top, ctx, size) }
        if track.clips.isEmpty, model.recording?.track != index {
            let text = L("Empty track") as NSString
            text.draw(at: CGPoint(x: size.width / 2 + 14, y: top + Self.rowHeight / 2 - 8), withAttributes: [
                .font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor(white: 0.45, alpha: 1),
            ])
        }
    }

    private func drawClip(_ c: Clip, _ r: CGRect, _ color: UIColor, _ track: Track, _ ctx: CGContext, _ size: CGSize) {
        let selected = model.selection.contains(c.id)
        let body = r.insetBy(dx: 0.75, dy: 0)
        ctx.saveGState()
        ctx.addPath(UIBezierPath(roundedRect: body, cornerRadius: min(9, body.width / 2)).cgPath)
        ctx.clip()
        ctx.setFillColor(color.withAlphaComponent(selected ? 0.32 : 0.2).cgColor)
        ctx.fill(body)

        if let peaks = model.peaks[c.assetID] {
            let gain = CGFloat(powf(10, (c.gainDB + track.gainDB) / 20))
            let fades = c.fittedFades, length = c.length
            let mid = body.minY + 14 + (body.height - 14) / 2, half = (body.height - 20) / 2
            let step: CGFloat = 3
            // Align bars to the clip, not the screen, so they do not shimmer while scrolling.
            var px = r.minX + max(0, floor(-r.minX / step)) * step
            let end = min(r.maxX, size.width)
            let perPoint = Double(projectSampleRate) / Double(pps)
            var bars: [CGRect] = []
            while px < end {
                let offset = Int(Double(px - r.minX) * perPoint)
                let a = c.sourceStart + Int(Double(offset) * c.speed)
                let v = peaks.range(a, a + max(1, Int(Double(step) * perPoint * c.speed)))
                var g = gain
                if fades.in > 0, offset < fades.in { g *= CGFloat(offset) / CGFloat(fades.in) }
                if fades.out > 0, offset > length - fades.out { g *= max(0, CGFloat(length - offset) / CGFloat(fades.out)) }
                let h = min(half, max(0.75, CGFloat(max(v.max, -v.min)) * g * half))
                bars.append(CGRect(x: px, y: mid - h, width: 2, height: 2 * h))
                px += step
            }
            ctx.setFillColor(color.cgColor)
            ctx.fill(bars)
            drawFade(from: r.minX, to: r.minX + points(fades.in), body, ctx)
            drawFade(from: r.maxX, to: r.maxX - points(fades.out), body, ctx)
        }

        var label = c.name
        if c.speed != 1 { label += String(format: "  %.2fx", c.speed) }
        if c.pitchSemitones != 0 { label += String(format: "  %+.1f st", c.pitchSemitones) }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let left = max(r.minX, 0) + 7
        let width = min(r.maxX, size.width) - left - 5
        if width > 24 {
            (label as NSString).draw(in: CGRect(x: left, y: body.minY + 2, width: width, height: 14), withAttributes: [
                .font: UIFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: UIColor.white.withAlphaComponent(0.9), .paragraphStyle: style,
            ])
        }
        ctx.restoreGState()

        guard selected else { return }
        ctx.setStrokeColor(UIColor.white.cgColor)
        ctx.setLineWidth(2)
        ctx.addPath(UIBezierPath(roundedRect: body.insetBy(dx: 1, dy: 1), cornerRadius: min(8, body.width / 2)).cgPath)
        ctx.strokePath()
        guard model.selection.count == 1 else { return }
        for left in [true, false] {
            let hx = left ? body.minX - Self.handleWidth + 2 : body.maxX - 2
            let handle = CGRect(x: hx, y: body.minY, width: Self.handleWidth, height: body.height)
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.addPath(UIBezierPath(roundedRect: handle, byRoundingCorners: left ? [.topLeft, .bottomLeft] : [.topRight, .bottomRight],
                                     cornerRadii: CGSize(width: 7, height: 7)).cgPath)
            ctx.fillPath()
            ctx.setFillColor(UIColor(Theme.background).cgColor)
            ctx.fill(CGRect(x: handle.midX - 1, y: handle.midY - 9, width: 2, height: 18))
        }
    }

    private func drawFade(from edge: CGFloat, to inner: CGFloat, _ body: CGRect, _ ctx: CGContext) {
        guard abs(inner - edge) > 2 else { return }
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.35).cgColor)
        ctx.move(to: CGPoint(x: edge, y: body.minY))
        ctx.addLine(to: CGPoint(x: inner, y: body.minY))
        ctx.addLine(to: CGPoint(x: edge, y: body.maxY))
        ctx.closePath()
        ctx.fillPath()
    }

    private func drawRecording(_ rec: LiveRecording, _ top: CGFloat, _ ctx: CGContext, _ size: CGSize) {
        let left = x(rec.start), right = x(rec.start + rec.frames)
        let r = CGRect(x: left, y: top, width: max(2, right - left), height: Self.rowHeight)
        ctx.setFillColor(UIColor(Theme.record).withAlphaComponent(0.22).cgColor)
        ctx.fill(r)
        let count = rec.peaks.count / 2
        guard count > 0 else { return }
        let unit = points(WaveformPeaks.base)
        var bars: [CGRect] = []
        let step: CGFloat = 3
        var px = left + max(0, floor(-left / step)) * step
        while px < min(right, size.width) {
            let a = Int((px - left) / unit), b = max(a + 1, Int((px - left + step) / unit))
            guard a < count else { break }
            var peak: Int8 = 0
            for k in a..<min(b, count) { peak = max(peak, max(rec.peaks[2 * k + 1], rec.peaks[2 * k] == .min ? 127 : -rec.peaks[2 * k])) }
            let h = max(0.75, CGFloat(peak) / 127 * (Self.rowHeight - 12) / 2)
            bars.append(CGRect(x: px, y: r.midY - h, width: 2, height: 2 * h))
            px += step
        }
        ctx.setFillColor(UIColor(Theme.record).cgColor)
        ctx.fill(bars)
    }
}

private final class TimelineCanvas: UIView {
    weak var owner: TimelineUIView?
    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        owner?.draw(in: ctx, size: bounds.size)
    }
}
