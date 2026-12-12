import Charts
import LoggerKit
import SwiftUI

/// Pre-computed, downsampled series for a visible time window (keeps rendering fast for 64 000 samples).
struct ChartData: Equatable {
    var temp: [ChartPoint] = []
    var hum: [ChartPoint] = []
    var dew: [ChartPoint] = []
    var domain: ClosedRange<Date> = Date()...Date().addingTimeInterval(1)
    var tempDomain: ClosedRange<Double> = 0...1
    var humDomain: ClosedRange<Double> = 0...100
    var stats: SeriesStatistics = .empty
    var range: Range<Int> = 0..<0

    static func == (a: ChartData, b: ChartData) -> Bool {
        a.domain == b.domain && a.temp.count == b.temp.count && a.range == b.range && a.tempDomain == b.tempDomain && a.humDomain == b.humDomain
    }

    static func indexRange(_ r: [Reading], _ window: ClosedRange<Date>?) -> Range<Int> {
        guard let w = window, !r.isEmpty else { return 0..<r.count }
        func lower(_ d: Date) -> Int {
            var lo = 0, hi = r.count
            while lo < hi { let m = (lo + hi) / 2; if r[m].date < d { lo = m + 1 } else { hi = m } }
            return lo
        }
        let a = max(0, lower(w.lowerBound) - 1)
        let b = min(r.count, lower(w.upperBound) + 1)
        return a..<max(a, b)
    }

    static func make(_ s: LoggerSession, window: ClosedRange<Date>?, unit: TemperatureUnit, thresholds: Bool, dew: Bool, maxPoints: Int = 1400) -> ChartData {
        var d = ChartData()
        let r = s.readings
        guard let first = r.first, let last = r.last else { return d }
        d.range = indexRange(r, window)
        let slice = r[d.range]
        d.temp = Downsampler.minMax(slice, value: { unit.fromCelsius($0.temperature) }, maxPoints: maxPoints)
        d.hum = Downsampler.minMax(slice, value: \.humidity, maxPoints: maxPoints)
        if dew {
            d.dew = Downsampler.minMax(slice, value: { unit.fromCelsius(Statistics.dewPoint(temperature: $0.temperature, humidity: $0.humidity)) }, maxPoints: maxPoints / 2)
                .filter { $0.value.isFinite }
        }
        d.stats = Statistics.summarize(slice)
        let span = max(last.date.timeIntervalSince(first.date), 60)
        d.domain = window ?? first.date...first.date.addingTimeInterval(span)
        var lo = unit.fromCelsius(d.stats.minTemperature), hi = unit.fromCelsius(d.stats.maxTemperature)
        if dew, let m = d.dew.map(\.value).min() { lo = min(lo, m) }
        if thresholds {
            let st = s.settings
            let th = unit.fromCelsius(st[alarm: .temperatureHigh].threshold), tl = unit.fromCelsius(st[alarm: .temperatureLow].threshold)
            // Only stretch the axis to thresholds that are reasonably close to the data.
            let pad = max(hi - lo, 4) * 0.6
            if th < hi + pad { hi = max(hi, th) }
            if tl > lo - pad { lo = min(lo, tl) }
        }
        let p = max((hi - lo) * 0.08, 0.5)
        d.tempDomain = (lo - p)...(hi + p)
        let hlo = max(0, d.stats.minHumidity - 5), hhi = min(100, d.stats.maxHumidity + 5)
        d.humDomain = hlo...max(hhi, hlo + 5)
        return d
    }

    /// Maps a humidity value onto the temperature axis (for the combined dual-axis chart).
    func humToTempAxis(_ h: Double) -> Double {
        let f = (h - humDomain.lowerBound) / (humDomain.upperBound - humDomain.lowerBound)
        return tempDomain.lowerBound + f * (tempDomain.upperBound - tempDomain.lowerBound)
    }
    func tempAxisToHum(_ y: Double) -> Double {
        let f = (y - tempDomain.lowerBound) / (tempDomain.upperBound - tempDomain.lowerBound)
        return humDomain.lowerBound + f * (humDomain.upperBound - humDomain.lowerBound)
    }
}

struct ChartPanel: View {
    let session: LoggerSession
    @Binding var window: ClosedRange<Date>?
    @Binding var highlighted: Int?
    @Environment(AppModel.self) private var app
    @State private var data = ChartData()

    private var unit: TemperatureUnit { app.prefs.displayUnit }

    private var key: String {
        "\(session.id)-\(session.readings.count)-\(window?.lowerBound.timeIntervalSince1970 ?? 0)-\(window?.upperBound.timeIntervalSince1970 ?? 0)-\(unit.rawValue)-\(app.prefs.showThresholds)-\(app.prefs.showDewPoint)"
    }

    var body: some View {
        let prefs = app.prefs
        VStack(spacing: 6) {
            HStack(spacing: 14) {
                Toggle(isOn: Binding(get: { prefs.showTemperature }, set: { prefs.showTemperature = $0 })) { Label("Temperature", systemImage: "thermometer.medium").foregroundStyle(Color.temperature) }
                Toggle(isOn: Binding(get: { prefs.showHumidity }, set: { prefs.showHumidity = $0 })) { Label("Humidity", systemImage: "humidity").foregroundStyle(Color.humidity) }
                    .disabled(session.hasTemperatureOnly)
                Toggle(isOn: Binding(get: { prefs.showDewPoint }, set: { prefs.showDewPoint = $0 })) { Text("Dew point").foregroundStyle(Color.dewPoint) }
                Toggle("Alarm limits", isOn: Binding(get: { prefs.showThresholds }, set: { prefs.showThresholds = $0 }))
                Toggle("Comfort zone", isOn: Binding(get: { prefs.showComfortBand }, set: { prefs.showComfortBand = $0 }))
                Spacer()
                Picker("", selection: Binding(get: { prefs.splitCharts }, set: { prefs.splitCharts = $0 })) {
                    Image(systemName: "square.stack").help("Combined chart (two axes)").tag(false)
                    Image(systemName: "rectangle.split.1x2").help("Separate charts").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 90)
                Button { zoom(0.5) } label: { Image(systemName: "plus.magnifyingglass") }.help("Zoom in")
                Button { zoom(2) } label: { Image(systemName: "minus.magnifyingglass") }.help("Zoom out")
                Button { pan(-0.5) } label: { Image(systemName: "chevron.left") }.help("Scroll back").disabled(window == nil)
                Button { pan(0.5) } label: { Image(systemName: "chevron.right") }.help("Scroll forward").disabled(window == nil)
                Button { window = nil } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.help("Show everything").disabled(window == nil)
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)

            if session.readings.isEmpty {
                ContentUnavailableView("No readings yet", systemImage: "chart.xyaxis.line", description: Text("The record is empty. Readings appear here as soon as the logger stores them."))
            } else if prefs.splitCharts {
                VStack(spacing: 4) {
                    if prefs.showTemperature || session.hasTemperatureOnly { mainChart(mode: .temperature) }
                    if prefs.showHumidity && !session.hasTemperatureOnly { mainChart(mode: .humidity) }
                }
            } else {
                mainChart(mode: .combined)
            }
            if session.readings.count > 2 {
                OverviewStrip(session: session, window: $window)
                    .frame(height: 34)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: key) {
            let s = session, w = window, u = unit, th = app.prefs.showThresholds, dp = app.prefs.showDewPoint
            let d = await Task.detached(priority: .userInitiated) { ChartData.make(s, window: w, unit: u, thresholds: th, dew: dp) }.value
            data = d
        }
    }

    enum Mode { case combined, temperature, humidity }

    @ViewBuilder
    private func mainChart(mode: Mode) -> some View {
        SeriesChart(data: data, session: session, mode: mode, unit: unit, window: $window, highlighted: $highlighted)
            .frame(minHeight: mode == .combined ? 150 : 90, maxHeight: .infinity)
            .layoutPriority(1)
    }

    private func fullDomain() -> ClosedRange<Date>? {
        guard let f = session.readings.first?.date, let l = session.readings.last?.date, l > f else { return nil }
        return f...l
    }

    private func zoom(_ factor: Double) {
        guard let full = fullDomain() else { return }
        let cur = window ?? full
        let mid = cur.lowerBound.addingTimeInterval(cur.upperBound.timeIntervalSince(cur.lowerBound) / 2)
        let half = max(cur.upperBound.timeIntervalSince(cur.lowerBound) * factor / 2, Double(session.intervalSeconds) * 5)
        var lo = mid.addingTimeInterval(-half), hi = mid.addingTimeInterval(half)
        if lo < full.lowerBound { hi = hi.addingTimeInterval(full.lowerBound.timeIntervalSince(lo)); lo = full.lowerBound }
        if hi > full.upperBound { lo = lo.addingTimeInterval(-hi.timeIntervalSince(full.upperBound)); hi = full.upperBound }
        lo = max(lo, full.lowerBound)
        window = (lo <= full.lowerBound && hi >= full.upperBound) ? nil : lo...hi
    }

    private func pan(_ fraction: Double) {
        guard let full = fullDomain(), let cur = window else { return }
        let len = cur.upperBound.timeIntervalSince(cur.lowerBound)
        var lo = cur.lowerBound.addingTimeInterval(len * fraction)
        lo = min(max(lo, full.lowerBound), full.upperBound.addingTimeInterval(-len))
        window = lo...lo.addingTimeInterval(len)
    }
}

struct SeriesChart: View {
    let data: ChartData
    let session: LoggerSession
    let mode: ChartPanel.Mode
    let unit: TemperatureUnit
    @Binding var window: ClosedRange<Date>?
    @Binding var highlighted: Int?
    @Environment(AppModel.self) private var app

    private var showT: Bool { mode == .temperature || (mode == .combined && (app.prefs.showTemperature || session.hasTemperatureOnly)) }
    private var showH: Bool { !session.hasTemperatureOnly && (mode == .humidity || (mode == .combined && app.prefs.showHumidity)) }
    private var yDomain: ClosedRange<Double> { mode == .humidity ? data.humDomain : data.tempDomain }

    private func yHum(_ h: Double) -> Double { mode == .humidity ? h : data.humToTempAxis(h) }

    var body: some View {
        let st = session.settings
        Chart {
            if app.prefs.showComfortBand {
                if mode != .humidity && showT {
                    RectangleMark(xStart: .value("t", data.domain.lowerBound), xEnd: .value("t", data.domain.upperBound),
                                  yStart: .value("y", unit.fromCelsius(app.prefs.comfortTempLow)), yEnd: .value("y", unit.fromCelsius(app.prefs.comfortTempHigh)))
                        .foregroundStyle(Color.green.opacity(0.08))
                } else if mode == .humidity {
                    RectangleMark(xStart: .value("t", data.domain.lowerBound), xEnd: .value("t", data.domain.upperBound),
                                  yStart: .value("y", app.prefs.comfortHumLow), yEnd: .value("y", app.prefs.comfortHumHigh))
                        .foregroundStyle(Color.green.opacity(0.08))
                }
            }
            if showT {
                ForEach(data.temp) { p in
                    LineMark(x: .value("Time", p.date), y: .value("Temperature", p.value), series: .value("Series", "T"))
                        .foregroundStyle(Color.temperature)
                        .lineStyle(StrokeStyle(lineWidth: 1.6))
                        .interpolationMethod(.linear)
                }
                if app.prefs.showDewPoint {
                    ForEach(data.dew) { p in
                        LineMark(x: .value("Time", p.date), y: .value("Dew point", p.value), series: .value("Series", "D"))
                            .foregroundStyle(Color.dewPoint.opacity(0.8))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
            }
            if showH {
                ForEach(data.hum) { p in
                    LineMark(x: .value("Time", p.date), y: .value("Humidity", yHum(p.value)), series: .value("Series", "H"))
                        .foregroundStyle(Color.humidity)
                        .lineStyle(StrokeStyle(lineWidth: 1.4))
                }
            }
            if app.prefs.showThresholds {
                if showT {
                    thresholdRule(unit.fromCelsius(st[alarm: .temperatureHigh].threshold), "High \(Fmt.temp(st[alarm: .temperatureHigh].threshold, unit))", .temperature)
                    thresholdRule(unit.fromCelsius(st[alarm: .temperatureLow].threshold), "Low \(Fmt.temp(st[alarm: .temperatureLow].threshold, unit))", .temperature)
                }
                if showH {
                    thresholdRule(yHum(st[alarm: .humidityHigh].threshold), "High \(Fmt.hum(st[alarm: .humidityHigh].threshold))", .humidity)
                    thresholdRule(yHum(st[alarm: .humidityLow].threshold), "Low \(Fmt.hum(st[alarm: .humidityLow].threshold))", .humidity)
                }
            }
            ForEach(session.marks) { m in
                if data.domain.contains(m.date) {
                    PointMark(x: .value("Time", m.date), y: .value("Mark", mode == .humidity ? m.humidity : unit.fromCelsius(m.temperature)))
                        .symbol(.diamond)
                        .symbolSize(70)
                        .foregroundStyle(.orange)
                        .annotation(position: .top) { Image(systemName: "flag.fill").font(.caption2).foregroundStyle(.orange) }
                }
            }
            if let i = highlighted, i < session.readings.count {
                let r = session.readings[i]
                RuleMark(x: .value("Selected", r.date)).foregroundStyle(.secondary).lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))
            }
        }
        .chartXScale(domain: data.domain)
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 8)) { v in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: xFormat)
            }
        }
        .chartYAxis {
            if mode != .humidity && showT {
                AxisMarks(position: .leading) { v in
                    AxisGridLine()
                    AxisValueLabel { if let d = v.as(Double.self) { Text(String(format: "%.1f", d)) } }
                }
            }
            if showH {
                if mode == .humidity {
                    AxisMarks(position: .leading) { v in
                        AxisGridLine()
                        AxisValueLabel { if let d = v.as(Double.self) { Text(String(format: "%.0f%%", d)) } }
                    }
                } else {
                    AxisMarks(position: .trailing, values: humTicks()) { v in
                        AxisValueLabel { if let d = v.as(Double.self) { Text(String(format: "%.0f%%", data.tempAxisToHum(d))).foregroundStyle(Color.humidity) } }
                    }
                }
            }
        }
        .chartYAxisLabel(position: .top, alignment: .leading, spacing: 2) {
            if mode == .humidity || showT {
                Text(mode == .humidity ? "%RH" : unit.symbol).font(.caption2).foregroundStyle(mode == .humidity ? Color.humidity : Color.temperature)
            }
        }
        .chartOverlay { proxy in
            ChartInteraction(proxy: proxy, data: data, session: session, mode: mode, unit: unit, window: $window, highlighted: $highlighted)
        }
        .animation(nil, value: data)
    }

    private var xFormat: Date.FormatStyle {
        let span = data.domain.upperBound.timeIntervalSince(data.domain.lowerBound)
        if span > 6 * 86_400 { return .dateTime.day().month(.abbreviated) }
        if span > 3 * 86_400 { return .dateTime.day().month(.abbreviated).hour() }
        if span > 86_400 { return .dateTime.day().month(.abbreviated).hour().minute() }
        if span > 600 { return .dateTime.hour().minute() }
        return .dateTime.hour().minute().second()
    }

    private func humTicks() -> [Double] {
        let lo = data.humDomain.lowerBound, hi = data.humDomain.upperBound
        let step: Double = (hi - lo) > 50 ? 10 : ((hi - lo) > 20 ? 5 : 2)
        var v = (lo / step).rounded(.up) * step
        var out: [Double] = []
        while v <= hi { out.append(data.humToTempAxis(v)); v += step }
        return out
    }

    @ChartContentBuilder
    private func thresholdRule(_ y: Double, _ label: String, _ color: Color) -> some ChartContent {
        if yDomain.contains(y) {
            RuleMark(y: .value("Limit", y))
                .foregroundStyle(color.opacity(0.55))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [6, 4]))
                // Temperature limits are labelled on the left, humidity limits on the right, so they never overlap.
                .annotation(position: .top, alignment: color == .humidity ? .trailing : .leading) {
                    Text(label).font(.caption2).foregroundStyle(color.opacity(0.9))
                }
        }
    }
}

/// Hover read-out and drag-to-zoom. Lives in the overlay so hovering never re-renders the chart.
struct ChartInteraction: View {
    let proxy: ChartProxy
    let data: ChartData
    let session: LoggerSession
    let mode: ChartPanel.Mode
    let unit: TemperatureUnit
    @Binding var window: ClosedRange<Date>?
    @Binding var highlighted: Int?
    @State private var hoverX: CGFloat?
    @State private var dragStart: CGFloat?
    @State private var dragEnd: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let plot = proxy.plotFrame.map { geo[$0] } ?? geo.frame(in: .local)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p): hoverX = p.x
                        case .ended: hoverX = nil
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged { v in dragStart = v.startLocation.x; dragEnd = v.location.x; hoverX = nil }
                            .onEnded { v in
                                defer { dragStart = nil; dragEnd = nil }
                                let a = min(v.startLocation.x, v.location.x) - plot.minX, b = max(v.startLocation.x, v.location.x) - plot.minX
                                guard b - a > 6, let d1: Date = proxy.value(atX: a), let d2: Date = proxy.value(atX: b) else { return }
                                let minLen = Double(session.intervalSeconds) * 4
                                if d2.timeIntervalSince(d1) >= minLen { window = d1...d2 }
                            }
                    )
                    .onTapGesture(count: 2) { window = nil }
                    .onTapGesture { if let x = hoverX, let r = nearest(x - plot.minX) { highlighted = r.index } }

                if let s = dragStart, let e = dragEnd {
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.15))
                        .overlay(Rectangle().stroke(Color.accentColor.opacity(0.6), lineWidth: 1))
                        .frame(width: abs(e - s), height: plot.height)
                        .offset(x: min(s, e), y: plot.minY)
                        .allowsHitTesting(false)
                }
                if let x = hoverX, x >= plot.minX, x <= plot.maxX, let r = nearest(x - plot.minX), let px = proxy.position(forX: r.date) {
                    let lineX = px + plot.minX
                    Rectangle().fill(Color.primary.opacity(0.35)).frame(width: 1, height: plot.height)
                        .offset(x: lineX, y: plot.minY).allowsHitTesting(false)
                    tooltip(r)
                        .fixedSize()
                        .offset(x: lineX + (lineX > geo.size.width - 190 ? -180 : 10), y: plot.minY + 6)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func nearest(_ x: CGFloat) -> Reading? {
        guard let d: Date = proxy.value(atX: x), !session.readings.isEmpty else { return nil }
        let r = session.readings
        var lo = 0, hi = r.count - 1
        while lo < hi { let m = (lo + hi) / 2; if r[m].date < d { lo = m + 1 } else { hi = m } }
        if lo > 0, abs(r[lo - 1].date.timeIntervalSince(d)) < abs(r[lo].date.timeIntervalSince(d)) { lo -= 1 }
        return r[lo]
    }

    private func tooltip(_ r: Reading) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("#\(r.index + 1)  \(Fmt.dateTime.string(from: r.date))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Text(Fmt.temp(r.temperature, unit, decimals: 2)).font(.callout.monospacedDigit().bold()).foregroundStyle(Color.temperature)
            if !session.hasTemperatureOnly {
                Text(Fmt.hum(r.humidity)).font(.callout.monospacedDigit().bold()).foregroundStyle(Color.humidity)
                let dp = Statistics.dewPoint(temperature: r.temperature, humidity: r.humidity)
                if dp.isFinite { Text("Dew point \(Fmt.temp(dp, unit))").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
    }
}

/// Mini chart of the whole record with a draggable window – the "scroll bar" of the main chart.
struct OverviewStrip: View {
    let session: LoggerSession
    @Binding var window: ClosedRange<Date>?
    @State private var points: [ChartPoint] = []
    @State private var dragOrigin: (Date, ClosedRange<Date>)?

    var body: some View {
        GeometryReader { geo in
            let full = fullRange
            let lo = points.map(\.value).min() ?? 0, hi = max(points.map(\.value).max() ?? 1, lo + 0.1)
            ZStack(alignment: .leading) {
                Chart(points) { p in
                    AreaMark(x: .value("t", p.date), yStart: .value("v", lo), yEnd: .value("v", p.value))
                        .foregroundStyle(Color.temperature.opacity(0.18))
                    LineMark(x: .value("t", p.date), y: .value("v", p.value))
                        .foregroundStyle(Color.temperature.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 0.8))
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartXScale(domain: full)
                .chartYScale(domain: lo...hi)
                if let w = window {
                    let x0 = x(w.lowerBound, full, geo.size.width), x1 = x(w.upperBound, full, geo.size.width)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.accentColor.opacity(0.18))
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.accentColor, lineWidth: 1.2))
                        .frame(width: max(4, x1 - x0))
                        .offset(x: x0)
                }
            }
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.06)))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let len = (window.map { $0.upperBound.timeIntervalSince($0.lowerBound) }) ?? full.upperBound.timeIntervalSince(full.lowerBound) / 10
                let total = full.upperBound.timeIntervalSince(full.lowerBound)
                let center = full.lowerBound.addingTimeInterval(Double(v.location.x / max(geo.size.width, 1)) * total)
                var lo = center.addingTimeInterval(-len / 2)
                lo = min(max(lo, full.lowerBound), full.upperBound.addingTimeInterval(-len))
                window = lo...lo.addingTimeInterval(len)
            })
            .help("Drag to move the visible part of the chart. Drag across the main chart to zoom, double-click it to show everything.")
        }
        .task(id: "\(session.id)-\(session.readings.count)") {
            let s = session
            points = await Task.detached { Downsampler.minMax(s.readings[...], value: \.temperature, maxPoints: 500) }.value
        }
    }

    private var fullRange: ClosedRange<Date> {
        guard let f = session.readings.first?.date, let l = session.readings.last?.date, l > f else { return Date()...Date().addingTimeInterval(1) }
        return f...l
    }

    private func x(_ d: Date, _ full: ClosedRange<Date>, _ w: CGFloat) -> CGFloat {
        let t = d.timeIntervalSince(full.lowerBound) / max(full.upperBound.timeIntervalSince(full.lowerBound), 1)
        return CGFloat(min(max(t, 0), 1)) * w
    }
}
