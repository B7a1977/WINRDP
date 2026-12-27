#if DEBUG
import Foundation
import MawjaCore

/// Deterministic project for UI tests and screenshots (launch argument -demoProject). Not in release builds.
enum DemoProject {
    static func install(in store: ProjectStore) {
        for p in store.list() { try? store.delete(p.id) }
        guard var p = try? store.create(name: "Demo") else { return }
        for (i, seconds) in [9, 6].enumerated() {
            let id = UUID()
            guard let w = try? PCMWriter(url: store.pcmURL(p.id, id), channels: 1) else { return }
            var x = [Float](repeating: 0, count: seconds * projectSampleRate)
            for n in x.indices {
                let t = Float(n) / Float(projectSampleRate)
                let gate: Float = t.truncatingRemainder(dividingBy: 3) < 2.2 ? 1 : 0
                let syllable = max(0, sinf(2 * .pi * (2.3 + Float(i)) * t))
                var v: Float = 0
                for h in 1...8 { v += sinf(2 * .pi * 130 * Float(h * (i + 1)) * t) / Float(h) }
                x[n] = 0.22 * v * gate * syllable
            }
            try? w.write(interleaved: x, frames: x.count)
            w.close()
            try? w.peaks.finish().save(to: store.peaksURL(p.id, id))
            if i == 1 { p.addTrack() }
            p.insert(AudioAsset(id: id, name: i == 0 ? "Voiceover" : "Music", frames: x.count, channels: 1), track: i, at: i * 48_000)
        }
        p.split(at: 4 * 48_000)
        try? store.save(p)
    }
}
#endif
