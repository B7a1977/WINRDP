import Foundation

/// Pure editing operations. Clips on one track never overlap.
public extension Project {
    static let minimumClipFrames = 480 // 10 ms

    private mutating func sortClips(_ t: Int) { tracks[t].clips.sort { $0.start < $1.start } }

    /// Closest start position to `wanted` where a clip of `length` fits without overlapping.
    func freeStart(track t: Int, wanted: Int, length: Int, ignoring ids: Set<UUID> = []) -> Int {
        let others = tracks[t].clips.filter { !ids.contains($0.id) }.sorted { $0.start < $1.start }
        let wanted = max(0, wanted)
        var best: Int?
        func consider(_ from: Int, _ to: Int?) {
            // The clip may start anywhere in from ... to - length.
            if let to, to - from < length { return }
            let hi = to.map { $0 - length } ?? Int.max
            let s = min(max(wanted, from), hi)
            if best == nil || abs(s - wanted) < abs(best! - wanted) { best = s }
        }
        var cursor = 0
        for c in others {
            if c.start > cursor { consider(cursor, c.start) }
            cursor = max(cursor, c.end)
        }
        consider(cursor, nil)
        return best ?? cursor
    }

    @discardableResult
    mutating func addTrack() -> Int {
        tracks.append(Track(name: "\(tracks.count + 1)"))
        return tracks.count - 1
    }

    mutating func removeTrack(_ id: UUID) {
        tracks.removeAll { $0.id == id }
        if tracks.isEmpty { addTrack() }
    }

    /// Places an asset at `position`, or the nearest gap that fits.
    @discardableResult
    mutating func insert(_ asset: AudioAsset, track t: Int, at position: Int) -> UUID {
        if self.asset(asset.id) == nil { assets.append(asset) }
        var clip = Clip(assetID: asset.id, name: asset.name, start: 0, sourceLength: asset.frames)
        clip.start = freeStart(track: t, wanted: position, length: clip.length)
        tracks[t].clips.append(clip)
        sortClips(t)
        return clip.id
    }

    mutating func move(_ id: UUID, toTrack t: Int, start: Int) {
        guard let at = locate(id), tracks.indices.contains(t) else { return }
        var clip = tracks[at.track].clips.remove(at: at.clip)
        clip.start = freeStart(track: t, wanted: start, length: clip.length)
        tracks[t].clips.append(clip)
        sortClips(t)
    }

    /// Splits every given clip under `position`. Returns the ids of the right-hand parts.
    @discardableResult
    mutating func split(at position: Int, clipIDs: Set<UUID>? = nil) -> [UUID] {
        var created: [UUID] = []
        for t in tracks.indices {
            for c in tracks[t].clips.indices {
                let clip = tracks[t].clips[c]
                if let clipIDs, !clipIDs.contains(clip.id) { continue }
                let offset = position - clip.start
                guard offset >= Self.minimumClipFrames, clip.length - offset >= Self.minimumClipFrames else { continue }
                let sourceOffset = Int((Double(offset) * clip.speed).rounded())
                var left = clip, right = clip
                left.sourceLength = sourceOffset
                left.fadeOut = 0
                left.fadeIn = min(clip.fadeIn, left.length)
                right.id = UUID()
                right.start = position
                right.sourceStart = clip.sourceStart + sourceOffset
                right.sourceLength = clip.sourceLength - sourceOffset
                right.fadeIn = 0
                right.fadeOut = min(clip.fadeOut, right.length)
                tracks[t].clips[c] = left
                tracks[t].clips.append(right)
                created.append(right.id)
                // Rounding of stretched lengths must not create an overlap.
                if left.end > right.start { tracks[t].clips[c].sourceLength -= Int((Double(left.end - right.start) * clip.speed).rounded(.up)) }
            }
            sortClips(t)
        }
        return created
    }

    /// Moves the left edge to timeline position `newStart`.
    mutating func trimStart(_ id: UUID, to newStart: Int) {
        guard let at = locate(id) else { return }
        let clip = tracks[at.track].clips[at.clip]
        let previousEnd = at.clip > 0 ? tracks[at.track].clips[at.clip - 1].end : 0
        let earliest = max(previousEnd, clip.start - Int(Double(clip.sourceStart) / clip.speed))
        let target = min(max(newStart, earliest), clip.end - Self.minimumClipFrames)
        var delta = Int((Double(target - clip.start) * clip.speed).rounded())
        delta = max(delta, -clip.sourceStart)
        var c = clip
        c.sourceStart += delta
        c.sourceLength -= delta
        c.start = target
        tracks[at.track].clips[at.clip] = c
    }

    /// Moves the right edge to timeline position `newEnd`.
    mutating func trimEnd(_ id: UUID, to newEnd: Int) {
        guard let at = locate(id) else { return }
        let clip = tracks[at.track].clips[at.clip]
        let available = (asset(clip.assetID)?.frames ?? clip.sourceStart + clip.sourceLength) - clip.sourceStart
        var latest = clip.start + Int(Double(available) / clip.speed)
        if at.clip + 1 < tracks[at.track].clips.count { latest = min(latest, tracks[at.track].clips[at.clip + 1].start) }
        let target = max(min(newEnd, latest), clip.start + Self.minimumClipFrames)
        tracks[at.track].clips[at.clip].sourceLength = min(available, Int((Double(target - clip.start) * clip.speed).rounded(.down)))
    }

    mutating func delete(_ ids: Set<UUID>, ripple: Bool = false) {
        for t in tracks.indices {
            if ripple {
                for c in tracks[t].clips.filter({ ids.contains($0.id) }).sorted(by: { $0.start > $1.start }) {
                    for i in tracks[t].clips.indices where tracks[t].clips[i].start > c.start {
                        tracks[t].clips[i].start -= c.length
                    }
                }
            }
            tracks[t].clips.removeAll { ids.contains($0.id) }
        }
    }

    /// Adds a copy of `clip` as close to `position` as possible.
    @discardableResult
    mutating func paste(_ clip: Clip, track t: Int, at position: Int) -> UUID? {
        guard tracks.indices.contains(t), asset(clip.assetID) != nil else { return nil }
        var c = clip
        c.id = UUID()
        c.start = freeStart(track: t, wanted: position, length: c.length)
        tracks[t].clips.append(c)
        sortClips(t)
        return c.id
    }

    @discardableResult
    mutating func duplicate(_ id: UUID) -> UUID? {
        guard let at = locate(id) else { return nil }
        let clip = tracks[at.track].clips[at.clip]
        // Make room right behind the original.
        for i in tracks[at.track].clips.indices where tracks[at.track].clips[i].start >= clip.end {
            tracks[at.track].clips[i].start += clip.length
        }
        return paste(clip, track: at.track, at: clip.end)
    }

    /// Changes speed or pitch and shifts later clips on the track so nothing overlaps.
    mutating func setSpeed(_ id: UUID, speed: Double, pitch: Float, preservePitch: Bool) {
        guard let at = locate(id) else { return }
        let oldEnd = tracks[at.track].clips[at.clip].end
        tracks[at.track].clips[at.clip].speed = min(max(speed, 0.25), 3)
        tracks[at.track].clips[at.clip].pitchSemitones = min(max(pitch, -12), 12)
        tracks[at.track].clips[at.clip].preservePitch = preservePitch
        let delta = tracks[at.track].clips[at.clip].end - oldEnd
        for i in tracks[at.track].clips.indices where i > at.clip { tracks[at.track].clips[i].start += delta }
    }

    /// Joins neighbours that are still contiguous parts of one recording, without rendering.
    /// Returns the joined clip, or nil when the selection needs a rendered merge.
    mutating func joinIfContiguous(_ ids: Set<UUID>) -> UUID? {
        guard ids.count > 1, let first = ids.first, let at = locate(first) else { return nil }
        let clips = tracks[at.track].clips.filter { ids.contains($0.id) }
        guard clips.count == ids.count else { return nil }
        for (a, b) in zip(clips, clips.dropFirst()) {
            guard a.assetID == b.assetID, a.speed == b.speed, a.pitchSemitones == b.pitchSemitones,
                  a.preservePitch == b.preservePitch, a.gainDB == b.gainDB,
                  a.sourceStart + a.sourceLength == b.sourceStart, abs(a.end - b.start) <= 1,
                  a.fadeOut == 0, b.fadeIn == 0 else { return nil }
        }
        var joined = clips[0]
        joined.sourceLength = clips.reduce(0) { $0 + $1.sourceLength }
        joined.fadeOut = clips.last!.fadeOut
        tracks[at.track].clips.removeAll { ids.contains($0.id) }
        tracks[at.track].clips.append(joined)
        sortClips(at.track)
        return joined.id
    }

    /// Replaces clips by one rendered asset that spans them.
    @discardableResult
    mutating func replace(_ ids: Set<UUID>, track t: Int, with asset: AudioAsset, at start: Int) -> UUID {
        tracks[t].clips.removeAll { ids.contains($0.id) }
        return insert(asset, track: t, at: start)
    }

    /// Cuts the given source ranges (frames relative to the asset) out of a clip and closes the gaps.
    @discardableResult
    mutating func removeSourceRanges(_ ranges: [Range<Int>], from id: UUID) -> Int {
        guard let at = locate(id), !ranges.isEmpty else { return 0 }
        let clip = tracks[at.track].clips[at.clip]
        let whole = clip.sourceStart..<(clip.sourceStart + clip.sourceLength)
        var kept: [Range<Int>] = []
        var cursor = whole.lowerBound
        for r in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let c = r.clamped(to: whole)
            if c.isEmpty { continue }
            if c.lowerBound - cursor >= Self.minimumClipFrames { kept.append(cursor..<c.lowerBound) }
            cursor = max(cursor, c.upperBound)
        }
        if whole.upperBound - cursor >= Self.minimumClipFrames { kept.append(cursor..<whole.upperBound) }
        guard !kept.isEmpty, kept != [whole] else { return 0 }

        let declick = 240
        var start = clip.start
        var pieces: [Clip] = []
        for (i, k) in kept.enumerated() {
            var p = clip
            if i > 0 { p.id = UUID() }
            p.sourceStart = k.lowerBound
            p.sourceLength = k.count
            p.start = start
            p.fadeIn = i == 0 && k.lowerBound == whole.lowerBound ? min(clip.fadeIn, p.length) : declick
            p.fadeOut = i == kept.count - 1 && k.upperBound == whole.upperBound ? min(clip.fadeOut, p.length) : declick
            start = p.end
            pieces.append(p)
        }
        let removed = clip.end - start
        tracks[at.track].clips.remove(at: at.clip)
        for i in tracks[at.track].clips.indices where tracks[at.track].clips[i].start >= clip.end {
            tracks[at.track].clips[i].start -= removed
        }
        tracks[at.track].clips.append(contentsOf: pieces)
        sortClips(at.track)
        return removed
    }

    /// Edges that dragged clips are attracted to.
    func snapPoints(excluding id: UUID?) -> [Int] {
        var points: Set<Int> = [0, playhead]
        for t in tracks { for c in t.clips where c.id != id { points.insert(c.start); points.insert(c.end) } }
        return points.sorted()
    }

    /// Assets no longer used by any clip.
    var unusedAssetIDs: Set<UUID> {
        let used = Set(tracks.flatMap { $0.clips.map(\.assetID) })
        return Set(assets.map(\.id)).subtracting(used)
    }
}

/// Snapshot based undo. Slider drags are coalesced by the caller through `begin`/`commit`.
public struct UndoHistory: Sendable {
    private var past: [Project.EditState] = []
    private var future: [Project.EditState] = []
    private let limit = 200

    public init() {}
    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    public mutating func record(_ previous: Project.EditState) {
        past.append(previous)
        if past.count > limit { past.removeFirst() }
        future.removeAll()
    }

    public mutating func undo(_ current: Project.EditState) -> Project.EditState? {
        guard let s = past.popLast() else { return nil }
        future.append(current)
        return s
    }

    public mutating func redo(_ current: Project.EditState) -> Project.EditState? {
        guard let s = future.popLast() else { return nil }
        past.append(current)
        return s
    }
}
