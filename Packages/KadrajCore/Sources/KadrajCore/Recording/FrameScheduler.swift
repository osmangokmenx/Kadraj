import Foundation

/// Decides which output frames exist. New screen content is encoded at its own timestamp, so scrolling keeps the
/// display's cadence; extra frames are added only while something drawn by Kadraj is moving.
struct FrameScheduler: Sendable {
    struct Plan: Equatable, Sendable {
        var times: [Double] = []
        /// Source frames shown together with a neighbour because they arrived faster than the frame rate.
        var coalesced = 0
        /// Animation frames given up after a stall.
        var late = 0
    }

    let interval: Double
    /// Longest gap without a frame. Keeps audio and video interleaved and makes seeking quick.
    let heartbeat: Double
    private(set) var last: Double?

    init(framesPerSecond: Double, heartbeat: Double = 0.5) {
        interval = 1 / framesPerSecond
        self.heartbeat = heartbeat
    }

    /// `sources` are media times newer than the last output, ascending. `animating(a, b)` tells if the scene differs.
    mutating func plan(sources: [Double], until limit: Double, animating: (Double, Double) -> Bool) -> Plan {
        var plan = Plan()
        func emit(_ time: Double, _ last: inout Double?) {
            plan.times.append(time)
            last = time
        }
        /// Fills the time up to `end`, leaving room for the frame that follows.
        func fill(_ end: Double, _ last: inout Double?) {
            guard var current = last else { return }
            let steps = Int((end - current) / interval)
            if steps > 12, animating(current, end) {
                // After a stall, jump ahead instead of falling further behind.
                plan.late += steps - 4
                current += Double(steps - 4) * interval
            }
            while current + interval * 1.5 <= end {
                let next = current + interval
                if next - (last ?? 0) >= heartbeat || animating(last ?? 0, next) { emit(next, &last) }
                current = next
            }
        }
        for source in sources where source <= limit {
            guard let previous = last else {
                emit(source, &last)
                continue
            }
            if source - previous < interval * 0.6 {
                plan.coalesced += 1
                continue
            }
            fill(source, &last)
            if source - (last ?? 0) >= interval * 0.45 { emit(source, &last) } else { plan.coalesced += 1 }
        }
        fill(limit, &last)
        return plan
    }
}
