import CAudioSupport
import XCTest

final class RingTests: XCTestCase {
    func testOrderAcrossThreads() {
        let ring = mw_ring_create(1024)!
        defer { mw_ring_destroy(ring) }
        mw_ring_set_playing(ring, true)
        let total = 200_000
        let done = expectation(description: "writer")
        DispatchQueue.global().async {
            var next = 0
            while next < total {
                let n = min(177, total - next)
                let block = (0..<n).map { Float(next + $0) }
                let w = Int(mw_ring_write(ring, block, block, Int32(n)))
                next += w
                if w == 0 { usleep(20) }
            }
            done.fulfill()
        }
        var expected = 0
        var l = [Float](repeating: 0, count: 256), r = l
        while expected < total {
            let n = Int(mw_ring_read(ring, &l, &r, 256, 7))
            for i in 0..<n where l[i] != Float(expected + i) { return XCTFail("frame \(expected + i)") }
            expected += n
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(mw_ring_read_index(ring), Int64(total))
    }

    func testFlushPauseAndLevels() {
        let ring = mw_ring_create(1000)!
        defer { mw_ring_destroy(ring) }
        let a = [Float](repeating: 0.5, count: 400), b = [Float](repeating: -0.25, count: 300)
        var l = [Float](repeating: 9, count: 100), r = l
        mw_ring_write(ring, a, a, 400)
        XCTAssertEqual(mw_ring_read(ring, &l, &r, 100, 1), 0) // paused: silence
        XCTAssertEqual(l, [Float](repeating: 0, count: 100))
        mw_ring_request_flush(ring)
        mw_ring_write(ring, b, b, 300)
        mw_ring_set_playing(ring, true)
        XCTAssertEqual(mw_ring_start_host_time(ring), 0)
        XCTAssertEqual(mw_ring_read(ring, &l, &r, 100, 42), 100)
        XCTAssertEqual(l[0], -0.25)
        XCTAssertEqual(mw_ring_start_host_time(ring), 42)
        XCTAssertEqual(mw_ring_read_index(ring), 500)
        var v: (Float, Float, Float, Float) = (0, 0, 0, 0)
        mw_ring_take_levels(ring, &v.0, &v.1, &v.2, &v.3)
        XCTAssertEqual(v.0, 0.25); XCTAssertEqual(v.3, 0.25, accuracy: 1e-4)
        mw_ring_take_levels(ring, &v.0, &v.1, &v.2, &v.3)
        XCTAssertEqual(v.0, 0)
    }
}
