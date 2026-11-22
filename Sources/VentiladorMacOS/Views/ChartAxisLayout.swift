import Foundation

/// Presentation-only scale for line charts. Keep familiar tick intervals and
/// enough vertical space for their labels instead of forcing every 10 units.
struct ChartAxisLayout: Equatable {
    let domain: ClosedRange<Double>
    let ticks: [Double]

    init(values: [Double], height: Double, minimumSpan: Double) {
        let values = values.filter(\.isFinite)
        guard let minimum = values.min(), let maximum = values.max() else {
            domain = 0...1
            ticks = [0, 1]
            return
        }
        let extent = maximum - minimum
        let span = max(extent, minimumSpan.isFinite && minimumSpan > 0 ? minimumSpan : 1)
        let center = minimum / 2 + maximum / 2
        let lower = max(0, min(minimum, center - span / 2) - span * 0.08)
        let upper = max(maximum, center + span / 2) + span * 0.08
        let safeHeight = height.isFinite ? max(height, 0) : 0
        let maximumTickCount = min(max(floor(safeHeight / 36), 2), 6)
        let approximateStep = (upper - lower) / (maximumTickCount - 1)
        let magnitude = pow(10, floor(log10(approximateStep)))
        guard lower.isFinite, upper.isFinite, magnitude.isFinite, magnitude > 0 else {
            domain = 0...1
            ticks = [0, 1]
            return
        }
        for factor in [1.0, 2, 2.5, 5, 10, 20] {
            let step = factor * magnitude
            let start = floor(lower / step) * step
            let end = ceil(upper / step) * step
            let intervals = (end - start) / step
            guard start.isFinite, end.isFinite, end > start,
                intervals.isFinite, intervals + 1 <= maximumTickCount
            else { continue }
            domain = start...end
            ticks = (0...Int(intervals.rounded())).map { start + Double($0) * step }
            return
        }
        domain = lower...upper
        ticks = [lower, upper]
    }
}
