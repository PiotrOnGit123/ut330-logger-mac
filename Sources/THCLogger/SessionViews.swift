import LoggerKit
import SwiftUI

/// Chart + statistics + data/alarm/mark/info tabs for one record (device or history).
struct SessionDetailView: View {
    let session: LoggerSession
    var isLive = false
    @Environment(AppModel.self) private var app
    @State private var window: ClosedRange<Date>?
    @State private var highlighted: Int?
    @State private var tab: Tab = .data

    enum Tab: String, CaseIterable, Identifiable {
        case data = "Data", alarms = "Alarms", marks = "Marks", info = "Information", daily = "Daily summary"
        var id: String { rawValue }
    }

    private var unit: TemperatureUnit { app.prefs.displayUnit }
    @AppStorage("chartFraction") private var chartFraction = 0.62

    var body: some View {
        ResizableSplit(fraction: $chartFraction, minTop: 300, minBottom: 160) {
            VStack(spacing: 10) {
                SummaryStrip(session: session, window: window)
                ChartPanel(session: session, window: $window, highlighted: $highlighted)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .clipped()
            .onChange(of: window) { _, w in app.chartWindow = w }
            .onChange(of: session.id) { _, _ in window = nil; app.chartWindow = nil }
        } bottom: {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases) { t in Text(label(t)).tag(t) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                Divider()
                switch tab {
                case .data: ReadingsTable(session: session, window: window, highlighted: $highlighted)
                case .alarms: AlarmsView(session: session)
                case .marks: MarksView(session: session, highlighted: $highlighted)
                case .info: InfoView(session: session)
                case .daily: DailySummaryView(session: session)
                }
            }
        }
        .onChange(of: session.id) { window = nil; highlighted = nil }
        .onChange(of: highlighted) { _, new in
            // Keep the highlighted reading visible in the chart.
            guard let i = new, i < session.readings.count, let w = window else { return }
            let d = session.readings[i].date
            if !w.contains(d) {
                let len = w.upperBound.timeIntervalSince(w.lowerBound)
                window = d.addingTimeInterval(-len / 2)...d.addingTimeInterval(len / 2)
            }
        }
    }

    private func label(_ t: Tab) -> String {
        switch t {
        case .data: return "Data (\(session.readings.count))"
        case .alarms:
            let n = session.alarmResults.filter(\.triggered).count
            return n > 0 ? "Alarms (\(n)) ⚠︎" : "Alarms"
        case .marks: return "Marks (\(session.marks.count))"
        default: return t.rawValue
        }
    }
}

// MARK: - Summary tiles

struct SummaryStrip: View {
    let session: LoggerSession
    let window: ClosedRange<Date>?
    @Environment(AppModel.self) private var app
    @State private var stats: SeriesStatistics = .empty

    var body: some View {
        let u = app.prefs.displayUnit
        let last = session.readings.last
        HStack(spacing: 10) {
            Tile(title: window == nil ? "Latest" : "Latest (record)", systemImage: "clock") {
                if let l = last {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(Fmt.temp(l.temperature, u)).font(.title2.bold().monospacedDigit()).foregroundStyle(Color.temperature)
                        if !session.hasTemperatureOnly { Text(Fmt.hum(l.humidity)).font(.title3.bold().monospacedDigit()).foregroundStyle(Color.humidity) }
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    Text(Fmt.dateTime.string(from: l.date)).font(.caption).foregroundStyle(.secondary)
                } else { Text("–").font(.title2) }
            }
            Tile(title: "Temperature", systemImage: "thermometer.medium") {
                statRow("max", Fmt.temp(stats.maxTemperature, u))
                statRow("min", Fmt.temp(stats.minTemperature, u))
                statRow("avg", Fmt.temp(stats.avgTemperature, u, decimals: 2))
            }
            if !session.hasTemperatureOnly {
                Tile(title: "Humidity", systemImage: "humidity") {
                    statRow("max", Fmt.hum(stats.maxHumidity))
                    statRow("min", Fmt.hum(stats.minHumidity))
                    statRow("avg", Fmt.hum(stats.avgHumidity))
                }
            }
            Tile(title: "MKT", systemImage: "function") {
                Text(Fmt.temp(stats.mkt, u, decimals: 2)).font(.title3.bold().monospacedDigit())
                if window == nil, let m = session.snapshot?.report.mkt, session.source != .imported, session.snapshot?.report.count == session.readings.count {
                    Text("logger: \(Fmt.temp(m, u, decimals: 2))").font(.caption).foregroundStyle(.secondary)
                }
                Text(window == nil ? "whole record" : "visible range").font(.caption).foregroundStyle(.secondary)
            }
            Tile(title: window == nil ? "Record" : "Visible range", systemImage: "calendar") {
                statRow("samples", "\(stats.count)")
                statRow("span", Fmt.duration(stats.duration + Double(session.intervalSeconds)))
                statRow("interval", Formatters.duration(session.intervalSeconds))
            }
            AlarmTile(session: session)
        }
        .fixedSize(horizontal: false, vertical: true)
        .task(id: "\(session.id)-\(session.readings.count)-\(window?.lowerBound.timeIntervalSince1970 ?? 0)-\(window?.upperBound.timeIntervalSince1970 ?? 0)") {
            let s = session, w = window
            stats = await Task.detached { Statistics.summarize(s.readings[ChartData.indexRange(s.readings, w)]) }.value
        }
    }

    private func statRow(_ k: String, _ v: String) -> some View {
        HStack(spacing: 6) {
            Text(k).font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            Text(v).font(.callout.monospacedDigit())
        }
    }
}

struct Tile<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: systemImage).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.15)))
    }
}

struct AlarmTile: View {
    let session: LoggerSession
    var body: some View {
        let alarms = session.alarmResults
        let triggered = alarms.filter(\.triggered)
        Tile(title: "Alarms", systemImage: triggered.isEmpty ? "checkmark.seal" : "exclamationmark.triangle.fill") {
            if triggered.isEmpty {
                Text("No alarm").font(.title3.bold()).foregroundStyle(.green)
            } else {
                Text("\(triggered.count) alarm\(triggered.count > 1 ? "s" : "")").font(.title3.bold()).foregroundStyle(.red)
                ForEach(triggered) { a in Text("\(a.kind.name) – \(Formatters.duration(a.durationSeconds))").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

// MARK: - Data table

struct ReadingsTable: View {
    let session: LoggerSession
    let window: ClosedRange<Date>?
    @Binding var highlighted: Int?
    @Environment(AppModel.self) private var app
    @State private var selection: Int?
    @State private var onlyAlarms = false

    var body: some View {
        let u = app.prefs.displayUnit
        let st = session.settings
        let range = ChartData.indexRange(session.readings, window)
        let rows: [Reading] = onlyAlarms
            ? session.readings[range].filter { r in AlarmKind.allCases.contains { AlarmEvaluator.isOutside($0, r, threshold: st[alarm: $0].threshold) } }
            : Array(session.readings[range])
        let markDates = Set(session.marks.map { $0.date.timeIntervalSince1970.rounded() })
        VStack(spacing: 0) {
            HStack {
                Text(window == nil ? "All \(rows.count) readings" : "\(rows.count) readings in the visible range").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Toggle("Only readings outside alarm limits", isOn: $onlyAlarms).toggleStyle(.checkbox).controlSize(.small)
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            Table(rows, selection: $selection) {
                TableColumn("No.") { r in
                    HStack(spacing: 3) {
                        Text("\(r.index + 1)").monospacedDigit()
                        if markDates.contains(r.date.timeIntervalSince1970.rounded()) { Image(systemName: "flag.fill").foregroundStyle(.orange).font(.caption2) }
                    }
                }.width(min: 50, ideal: 70, max: 90)
                TableColumn("Date & time") { r in Text(Fmt.dateTime.string(from: r.date)).monospacedDigit() }.width(min: 140, ideal: 160)
                TableColumn("Temperature (\(u.symbol))") { r in
                    let bad = AlarmEvaluator.isOutside(.temperatureHigh, r, threshold: st[alarm: .temperatureHigh].threshold) || AlarmEvaluator.isOutside(.temperatureLow, r, threshold: st[alarm: .temperatureLow].threshold)
                    Text(Fmt.tempValue(r.temperature, u, decimals: 2)).monospacedDigit().foregroundStyle(bad ? .red : .primary)
                }.width(min: 90, ideal: 110)
                TableColumn("Humidity (%RH)") { r in
                    let bad = AlarmEvaluator.isOutside(.humidityHigh, r, threshold: st[alarm: .humidityHigh].threshold) || AlarmEvaluator.isOutside(.humidityLow, r, threshold: st[alarm: .humidityLow].threshold)
                    Text(String(format: "%.1f", r.humidity)).monospacedDigit().foregroundStyle(bad ? .red : .primary)
                }.width(min: 90, ideal: 110)
                TableColumn("Dew point (\(u.symbol))") { r in
                    let dp = Statistics.dewPoint(temperature: r.temperature, humidity: r.humidity)
                    Text(dp.isFinite ? Fmt.tempValue(dp, u) : "–").monospacedDigit().foregroundStyle(.secondary)
                }.width(min: 80, ideal: 100)
                TableColumn("Abs. humidity (g/m³)") { r in
                    Text(String(format: "%.1f", Statistics.absoluteHumidity(temperature: r.temperature, humidity: r.humidity))).monospacedDigit().foregroundStyle(.secondary)
                }.width(min: 90, ideal: 120)
            }
            .tableStyle(.inset(alternatesRowBackgrounds: true))
            .onChange(of: selection) { _, s in highlighted = s }
            .onChange(of: highlighted) { _, h in if h != selection { selection = h } }
        }
    }
}

// MARK: - Alarms

struct AlarmsView: View {
    let session: LoggerSession
    @Environment(AppModel.self) private var app
    var body: some View {
        let u = app.prefs.displayUnit
        let results = session.alarmResults
        VStack(alignment: .leading, spacing: 8) {
            Table(results) {
                TableColumn("Alarm") { a in Label(a.kind.name, systemImage: a.kind.isTemperature ? "thermometer.medium" : "humidity") }
                TableColumn("Threshold") { a in Text((a.kind.isHigh ? "≥ " : "≤ ") + (a.kind.isTemperature ? Fmt.temp(a.setting.threshold, u) : Fmt.hum(a.setting.threshold))).monospacedDigit() }
                TableColumn("Mode") { a in Text(a.setting.mode.name) }
                TableColumn("Delay") { a in Text(Formatters.duration(a.setting.delaySeconds)) }
                TableColumn("Duration") { a in Text(Formatters.duration(a.durationSeconds)).monospacedDigit() }
                TableColumn("Count") { a in Text("\(a.count)").monospacedDigit() }
                TableColumn("Status") { a in
                    Text(a.triggered ? "Alarm" : "No alarm").bold().foregroundStyle(a.triggered ? .red : .green)
                }
            }
            .tableStyle(.inset(alternatesRowBackgrounds: true))
            Text(session.snapshot?.alarms.isEmpty == false
                 ? "Alarm results are calculated by the logger. Single: an alarm is raised when a reading stays beyond the threshold for at least the delay. Accumulate: when the total time beyond the threshold reaches the delay."
                 : "Alarm results were calculated by this app from the readings and the alarm settings.")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.bottom, 8)
        }
    }
}

// MARK: - Marks

struct MarksView: View {
    let session: LoggerSession
    @Binding var highlighted: Int?
    @Environment(AppModel.self) private var app
    var body: some View {
        let u = app.prefs.displayUnit
        if session.marks.isEmpty {
            ContentUnavailableView("No marks", systemImage: "flag", description: Text("While recording, hold ▶ on the logger for 3 seconds to mark the current reading (up to 10 marks)."))
        } else {
            Table(session.marks) {
                TableColumn("Date & time") { m in Text(Fmt.dateTime.string(from: m.date)).monospacedDigit() }
                TableColumn("Temperature") { m in Text(Fmt.temp(m.temperature, u, decimals: 2)).monospacedDigit() }
                TableColumn("Humidity") { m in Text(Fmt.hum(m.humidity)).monospacedDigit() }
                TableColumn("") { m in
                    Button("Show") {
                        if let i = session.readings.firstIndex(where: { abs($0.date.timeIntervalSince(m.date)) < Double(session.intervalSeconds) }) { highlighted = i }
                    }.controlSize(.small)
                }.width(60)
            }
        }
    }
}

// MARK: - Information

struct InfoView: View {
    let session: LoggerSession
    @Environment(AppModel.self) private var app
    @State private var notes = ""

    /// Values a CSV import cannot know are shown as "–".
    private func k(_ v: String) -> String { session.source == .imported ? "–" : v }

    var body: some View {
        let u = app.prefs.displayUnit
        let snap = session.snapshot
        let st = session.settings
        ScrollView {
            HStack(alignment: .top, spacing: 16) {
                GroupBox("Device") {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                        row("Model", snap?.info.model ?? "–")
                        row("Serial number", snap?.info.serialNumber ?? "–")
                        row("Device ID", k("\(st.deviceID)"))
                        row("Description", st.deviceDescription.isEmpty ? "–" : st.deviceDescription)
                        row("Time zone", k("UTC\(st.timeZoneOffsetHours >= 0 ? "+" : "")\(st.timeZoneOffsetHours)"))
                        row("Report language", k(st.reportLanguage.name))
                        row("Setting time", Fmt.date(snap?.info.settingTime))
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("Configuration") {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                        row("Start mode", k(snap?.report.startMode.shortName ?? st.startMode.shortName))
                        row("Status / stop mode", k(snap?.report.status.name ?? "–"))
                        row("Interval", Formatters.duration(session.intervalSeconds))
                        row("Start delay", k("\(snap?.report.startDelayMinutes ?? st.startDelayMinutes) min"))
                        row("Recording mode", k(st.recordingMode.shortName))
                        row("Stop with key", k(st.stopWithKey ? "Allowed" : "Not allowed"))
                        row("Temp. adjusting", k(String(format: "%+.1f %@", u.deltaFromCelsius(st.temperatureAdjust), u.symbol)))
                        row("Hum. adjusting", k(String(format: "%+.1f %%RH", st.humidityAdjust)))
                        if session.source == .imported {
                            Text("A CSV file does not contain the logger configuration.").font(.caption).foregroundStyle(.secondary).gridCellColumns(2)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("Record") {
                    let s = Statistics.summarize(session.readings)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                        row("Start", Fmt.date(s.start))
                        row("Stop", Fmt.date(s.end))
                        row("Total time", Fmt.duration(s.duration + Double(session.intervalSeconds)))
                        row("Quantity", "\(s.count)")
                        row("Memory used", String(format: "%.1f %% of %d", Double(s.count) / Double(LoggerSettings.capacity) * 100, LoggerSettings.capacity))
                        row("Max", "\(Fmt.temp(s.maxTemperature, u)) at \(Fmt.date(s.maxTemperatureDate))")
                        row("Min", "\(Fmt.temp(s.minTemperature, u)) at \(Fmt.date(s.minTemperatureDate))")
                        row("Std. deviation", String(format: "%.2f %@ / %.1f %%RH", u.deltaFromCelsius(s.stdDevTemperature), u.symbol, s.stdDevHumidity))
                        row("Source", session.source == .imported ? "Imported from \(URL(fileURLWithPath: session.importedFrom ?? "").lastPathComponent)" : (session.source == .demo ? "Demo logger" : "Downloaded \(Fmt.date(snap?.readAt))"))
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
            GroupBox("Notes") {
                TextEditor(text: $notes)
                    .font(.body)
                    .frame(minHeight: 60)
                    .onChange(of: notes) { _, n in if n != session.notes { app.updateNotes(session.id, n) } }
            }
            .padding(.horizontal, 12)
        }
        .onAppear { notes = session.notes }
        .onChange(of: session.id) { notes = session.notes }
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).textSelection(.enabled)
        }
    }
}

// MARK: - Daily summary (extra)

struct DailySummaryView: View {
    let session: LoggerSession
    @Environment(AppModel.self) private var app
    struct Day: Identifiable { let id: Date; let stats: SeriesStatistics }
    @State private var days: [Day] = []

    var body: some View {
        let u = app.prefs.displayUnit
        Table(days) {
            TableColumn("Day") { d in Text(Fmt.day.string(from: d.id)).monospacedDigit() }
            TableColumn("Samples") { d in Text("\(d.stats.count)").monospacedDigit() }
            TableColumn("T min") { d in Text(Fmt.temp(d.stats.minTemperature, u)).monospacedDigit() }
            TableColumn("T max") { d in Text(Fmt.temp(d.stats.maxTemperature, u)).monospacedDigit() }
            TableColumn("T avg") { d in Text(Fmt.temp(d.stats.avgTemperature, u, decimals: 2)).monospacedDigit() }
            TableColumn("MKT") { d in Text(Fmt.temp(d.stats.mkt, u, decimals: 2)).monospacedDigit() }
            TableColumn("H min") { d in Text(Fmt.hum(d.stats.minHumidity)).monospacedDigit() }
            TableColumn("H max") { d in Text(Fmt.hum(d.stats.maxHumidity)).monospacedDigit() }
            TableColumn("H avg") { d in Text(Fmt.hum(d.stats.avgHumidity)).monospacedDigit() }
        }
        .task(id: "\(session.id)-\(session.readings.count)") {
            let r = session.readings
            days = await Task.detached {
                let cal = Calendar.current
                var out: [Day] = []
                var i = 0
                while i < r.count {
                    let day = cal.startOfDay(for: r[i].date)
                    var j = i
                    while j < r.count, cal.isDate(r[j].date, inSameDayAs: day) { j += 1 }
                    out.append(Day(id: day, stats: Statistics.summarize(r[i..<j])))
                    i = j
                }
                return out
            }.value
        }
    }
}

/// Vertical split with a draggable divider; the top share is remembered between launches.
struct ResizableSplit<Top: View, Bottom: View>: View {
    @Binding var fraction: Double
    let minTop: CGFloat
    let minBottom: CGFloat
    @ViewBuilder var top: Top
    @ViewBuilder var bottom: Bottom
    @State private var dragStart: Double?

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let lo = min(minTop / max(h, 1), 0.9), hi = max(1 - minBottom / max(h, 1), lo)
            let f = min(max(fraction, lo), hi)
            VStack(spacing: 0) {
                top.frame(height: h * f - 3)
                ZStack {
                    Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
                    Capsule().fill(Color.secondary.opacity(0.35)).frame(width: 36, height: 4)
                }
                .frame(height: 6)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { v in
                        if dragStart == nil { dragStart = f }
                        fraction = min(max((dragStart ?? f) + v.translation.height / max(h, 1), lo), hi)
                    }
                    .onEnded { _ in dragStart = nil })
                .help("Drag to resize the chart and the table")
                bottom.frame(height: max(h * (1 - f) - 3, 0))
            }
        }
    }
}
