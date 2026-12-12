import Foundation

public struct SeriesStatistics: Equatable, Sendable {
    public var count: Int
    public var minTemperature: Double
    public var maxTemperature: Double
    public var avgTemperature: Double
    public var minHumidity: Double
    public var maxHumidity: Double
    public var avgHumidity: Double
    public var mkt: Double
    public var start: Date?
    public var end: Date?
    public var minTemperatureDate: Date?
    public var maxTemperatureDate: Date?
    public var minHumidityDate: Date?
    public var maxHumidityDate: Date?
    public var stdDevTemperature: Double
    public var stdDevHumidity: Double

    public static let empty = SeriesStatistics(count: 0, minTemperature: 0, maxTemperature: 0, avgTemperature: 0,
                                               minHumidity: 0, maxHumidity: 0, avgHumidity: 0, mkt: 0, start: nil, end: nil,
                                               minTemperatureDate: nil, maxTemperatureDate: nil, minHumidityDate: nil, maxHumidityDate: nil,
                                               stdDevTemperature: 0, stdDevHumidity: 0)
    public var duration: TimeInterval { guard let s = start, let e = end else { return 0 }; return e.timeIntervalSince(s) }
}

public enum Statistics {
    /// ΔH/R used for the Mean Kinetic Temperature (ΔH = 83.144 kJ/mol, R = 8.3144 J/mol·K).
    public static let mktActivation = 10_000.0

    /// Mean kinetic temperature (°C) of the given temperatures (°C).
    public static func mkt<S: Sequence>(_ temperatures: S) -> Double where S.Element == Double {
        var sum = 0.0
        var n = 0
        for t in temperatures {
            sum += exp(-mktActivation / (t + 273.15))
            n += 1
        }
        guard n > 0, sum > 0 else { return 0 }
        return mktActivation / -log(sum / Double(n)) - 273.15
    }

    public static func summarize<C: Collection>(_ r: C) -> SeriesStatistics where C.Element == Reading {
        guard let first = r.first else { return .empty }
        var s = SeriesStatistics.empty
        s.count = r.count
        s.minTemperature = first.temperature; s.maxTemperature = first.temperature
        s.minHumidity = first.humidity; s.maxHumidity = first.humidity
        s.minTemperatureDate = first.date; s.maxTemperatureDate = first.date
        s.minHumidityDate = first.date; s.maxHumidityDate = first.date
        var st = 0.0, sh = 0.0, st2 = 0.0, sh2 = 0.0, mk = 0.0
        var last = first
        for x in r {
            if x.temperature < s.minTemperature { s.minTemperature = x.temperature; s.minTemperatureDate = x.date }
            if x.temperature > s.maxTemperature { s.maxTemperature = x.temperature; s.maxTemperatureDate = x.date }
            if x.humidity < s.minHumidity { s.minHumidity = x.humidity; s.minHumidityDate = x.date }
            if x.humidity > s.maxHumidity { s.maxHumidity = x.humidity; s.maxHumidityDate = x.date }
            st += x.temperature; sh += x.humidity
            st2 += x.temperature * x.temperature; sh2 += x.humidity * x.humidity
            mk += exp(-mktActivation / (x.temperature + 273.15))
            last = x
        }
        let n = Double(r.count)
        s.avgTemperature = st / n
        s.avgHumidity = sh / n
        s.stdDevTemperature = sqrt(max(0, st2 / n - s.avgTemperature * s.avgTemperature))
        s.stdDevHumidity = sqrt(max(0, sh2 / n - s.avgHumidity * s.avgHumidity))
        s.mkt = mk > 0 ? mktActivation / -log(mk / n) - 273.15 : 0
        s.start = first.date
        s.end = last.date
        return s
    }

    /// Dew point (°C) using the Magnus formula.
    public static func dewPoint(temperature t: Double, humidity h: Double) -> Double {
        guard h > 0 else { return .nan }
        let a = 17.62, b = 243.12
        let g = log(h / 100) + a * t / (b + t)
        return b * g / (a - g)
    }

    /// Absolute humidity in g/m³.
    public static func absoluteHumidity(temperature t: Double, humidity h: Double) -> Double {
        let es = 6.112 * exp(17.67 * t / (t + 243.5))
        return es * h * 2.1674 / (273.15 + t)
    }
}

// MARK: - Alarm evaluation (mirrors the logger's rules, used for imported data and the simulator)

public enum AlarmEvaluator {
    public static func isOutside(_ kind: AlarmKind, _ r: Reading, threshold: Double) -> Bool {
        let v = kind.isTemperature ? r.temperature : r.humidity
        return kind.isHigh ? v >= threshold : v <= threshold
    }

    /// Single: an alarm is counted for every continuous excursion that lasts at least `delay`.
    /// Accumulate: one alarm when the total excursion time reaches `delay`.
    /// Duration = number of samples outside the threshold × interval.
    public static func evaluate(_ readings: [Reading], settings: LoggerSettings, intervalSeconds: Int) -> [AlarmResult] {
        AlarmKind.allCases.map { kind in
            let a = settings[alarm: kind]
            var outside = 0
            var run = 0
            var count = 0
            var countedThisRun = false
            for r in readings {
                if isOutside(kind, r, threshold: a.threshold) {
                    outside += 1
                    run += 1
                    if a.mode == .single, !countedThisRun, run * intervalSeconds >= a.delaySeconds || (a.delaySeconds == 0) {
                        count += 1
                        countedThisRun = true
                    }
                } else {
                    run = 0
                    countedThisRun = false
                }
            }
            if a.mode == .accumulate, outside > 0, outside * intervalSeconds >= a.delaySeconds { count = 1 }
            return AlarmResult(kind: kind, setting: a, count: count, durationSeconds: outside * intervalSeconds, triggered: count > 0)
        }
    }
}

// MARK: - Downsampling for fast charts

public struct ChartPoint: Identifiable, Hashable, Sendable {
    public var id: Int
    public var date: Date
    public var value: Double
}

public enum Downsampler {
    /// Min/max bucket downsampling. Keeps the extremes of every bucket so spikes stay visible.
    /// `values` must be in time order.
    public static func minMax(_ readings: ArraySlice<Reading>, value: (Reading) -> Double, maxPoints: Int) -> [ChartPoint] {
        let n = readings.count
        guard n > maxPoints, maxPoints >= 4 else {
            return readings.map { ChartPoint(id: $0.index, date: $0.date, value: value($0)) }
        }
        let buckets = maxPoints / 2
        var out: [ChartPoint] = []
        out.reserveCapacity(buckets * 2 + 2)
        let base = readings.startIndex
        for b in 0..<buckets {
            let lo = base + b * n / buckets
            let hi = base + min(n, (b + 1) * n / buckets)
            guard lo < hi else { continue }
            var minI = lo, maxI = lo
            var minV = value(readings[lo]), maxV = minV
            var i = lo + 1
            while i < hi {
                let v = value(readings[i])
                if v < minV { minV = v; minI = i }
                if v > maxV { maxV = v; maxI = i }
                i += 1
            }
            let (a, c) = minI <= maxI ? (minI, maxI) : (maxI, minI)
            out.append(ChartPoint(id: readings[a].index, date: readings[a].date, value: value(readings[a])))
            if c != a { out.append(ChartPoint(id: readings[c].index, date: readings[c].date, value: value(readings[c]))) }
        }
        return out
    }
}
