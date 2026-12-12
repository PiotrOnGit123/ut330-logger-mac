import AppKit
import Charts
import LoggerKit
import SwiftUI
import UniformTypeIdentifiers

enum ExportFormat: String, CaseIterable, Identifiable {
    case csv = "CSV", xlsx = "Excel (.xlsx)", pdf = "PDF report", png = "Chart image (PNG)", json = "JSON"
    var id: String { rawValue }
    var ext: String {
        switch self { case .csv: return "csv"; case .xlsx: return "xlsx"; case .pdf: return "pdf"; case .png: return "png"; case .json: return "json" }
    }
    var icon: String {
        switch self {
        case .csv: return "tablecells"; case .xlsx: return "tablecells.badge.ellipsis"; case .pdf: return "doc.richtext"
        case .png: return "photo"; case .json: return "curlybraces"
        }
    }
}

struct ExportMenu: View {
    let session: LoggerSession
    @Environment(AppModel.self) private var app

    var body: some View {
        Menu {
            Section("Whole record") {
                ForEach(ExportFormat.allCases) { f in
                    Button { Exporting.run(f, session: session, window: nil, app: app) } label: { Label(f.rawValue + "…", systemImage: f.icon) }
                }
            }
            if let w = app.chartWindow {
                Section("Visible chart range only") {
                    ForEach([ExportFormat.csv, .xlsx, .pdf, .png]) { f in
                        Button { Exporting.run(f, session: session, window: w, app: app) } label: { Label(f.rawValue + "…", systemImage: f.icon) }
                    }
                }
            }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
        .disabled(session.readings.isEmpty)
        .help("Export the readings as CSV, Excel, PDF report, chart image or JSON")
    }
}

@MainActor
enum Exporting {
    static func run(_ f: ExportFormat, session: LoggerSession, window: ClosedRange<Date>?, app: AppModel) {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let base = session.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        panel.nameFieldStringValue = base + (window != nil ? " (range)" : "") + "." + f.ext
        if let t = UTType(filenameExtension: f.ext) { panel.allowedContentTypes = [t] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard app.busy == nil else { return }
        let token = CancelToken()
        app.busy = BusyState(message: "Exporting \(f.rawValue)…", progress: f == .pdf ? 0 : nil, cancellable: f == .pdf, cancel: token)
        Task {
            defer { app.busy = nil }
            do {
                let data = try await make(f, session: session, window: window, prefs: app.prefs) { p in
                    app.busy?.progress = p
                    return !token.cancelled
                }
                try data.write(to: url, options: .atomic)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch is CancellationError {
            } catch {
                app.alert = AlertItem(title: "Export failed", message: error.localizedDescription)
            }
        }
    }

    static func make(_ f: ExportFormat, session: LoggerSession, window: ClosedRange<Date>?, prefs: Preferences,
                     progress: @escaping (Double) -> Bool = { _ in true }) async throws -> Data {
        let range = ChartData.indexRange(session.readings, window)
        let slice = session.readings[range]
        switch f {
        case .csv:
            // UTF-8 with BOM so Excel opens °C / %RH correctly.
            let o = prefs.exportOptions
            return await Task.detached { Data([0xEF, 0xBB, 0xBF]) + Data(Exporter.csv(session, readings: slice, options: o).utf8) }.value
        case .xlsx:
            let u = prefs.displayUnit
            return try await Task.detached { try Exporter.xlsx(session, readings: slice, unit: u) }.value
        case .json:
            return try await Task.detached { try Exporter.json(session) }.value
        case .pdf:
            return try await ReportRenderer.pdf(session, window: window, prefs: prefs, progress: progress)
        case .png:
            return ReportRenderer.png(session, window: window, prefs: prefs)
        }
    }
}

// MARK: - PDF / PNG report

@MainActor
enum ReportRenderer {
    static let pageSize = CGSize(width: 595, height: 842) // A4 @ 72 dpi
    static let rowsPerPage = 52

    /// Renders page by page and yields in between, so the app stays responsive for long reports.
    static func pdf(_ s: LoggerSession, window: ClosedRange<Date>?, prefs: Preferences,
                    progress: (Double) -> Bool = { _ in true }) async throws -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle as String: s.name, kCGPDFContextCreator as String: "UNI-T UT330 THC Logger"] as CFDictionary)
        else { return Data() }

        let range = ChartData.indexRange(s.readings, window)
        let slice = Array(s.readings[range])
        var pages: [AnyView] = [AnyView(ReportFirstPage(session: s, readings: slice, window: window, prefs: prefs))]
        if prefs.pdfIncludeTable {
            let chunks = stride(from: 0, to: slice.count, by: rowsPerPage * 2).map { Array(slice[$0..<min($0 + rowsPerPage * 2, slice.count)]) }
            for (i, c) in chunks.enumerated() {
                pages.append(AnyView(ReportTablePage(session: s, rows: c, unit: prefs.displayUnit, page: i + 2, rowsPerColumn: rowsPerPage)))
            }
        }
        let total = pages.count
        for (i, p) in pages.enumerated() {
            let view = p
                .overlay(alignment: .bottom) {
                    Text("UNI-T UT330 THC Logger • \(s.name) • page \(i + 1) of \(total)").font(.system(size: 7)).foregroundStyle(.gray).padding(.bottom, 14)
                }
                .frame(width: pageSize.width, height: pageSize.height)
                .background(Color.white)
                .environment(\.colorScheme, .light)
            let r = ImageRenderer(content: view)
            r.proposedSize = ProposedViewSize(pageSize)
            ctx.beginPDFPage(nil)
            r.render { _, draw in draw(ctx) }
            ctx.endPDFPage()
            if !progress(Double(i + 1) / Double(total)) { ctx.closePDF(); throw CancellationError() }
            if i % 4 == 3 { try? await Task.sleep(for: .milliseconds(1)) }
        }
        ctx.closePDF()
        return data as Data
    }

    static func png(_ s: LoggerSession, window: ClosedRange<Date>?, prefs: Preferences) -> Data {
        let range = ChartData.indexRange(s.readings, window)
        let view = VStack(alignment: .leading, spacing: 6) {
            Text(s.name).font(.headline)
            ReportChart(session: s, readings: Array(s.readings[range]), window: window, prefs: prefs)
        }
        .padding(20)
        .frame(width: 1400, height: 700)
        .background(Color.white)
        .environment(\.colorScheme, .light)
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let img = r.cgImage else { return Data() }
        let rep = NSBitmapImageRep(cgImage: img)
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }
}

struct ReportChart: View {
    let session: LoggerSession
    let readings: [Reading]
    let window: ClosedRange<Date>?
    let prefs: Preferences

    var body: some View {
        let unit = prefs.displayUnit
        let d = ChartData.make(session, window: window, unit: unit, thresholds: prefs.showThresholds, dew: false, maxPoints: 900)
        let st = session.settings
        let hasH = !session.hasTemperatureOnly
        Chart {
            ForEach(d.temp) { p in
                LineMark(x: .value("Time", p.date), y: .value("Value", p.value), series: .value("S", "T"))
                    .foregroundStyle(Color.temperature).lineStyle(StrokeStyle(lineWidth: 1))
            }
            if hasH {
                ForEach(d.hum) { p in
                    LineMark(x: .value("Time", p.date), y: .value("Value", d.humToTempAxis(p.value)), series: .value("S", "H"))
                        .foregroundStyle(Color.humidity).lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            if prefs.showThresholds {
                ForEach([AlarmKind.temperatureHigh, .temperatureLow], id: \.self) { k in
                    let v = unit.fromCelsius(st[alarm: k].threshold)
                    if d.tempDomain.contains(v) {
                        RuleMark(y: .value("Limit", v)).foregroundStyle(Color.temperature.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 0.7, dash: [4, 3]))
                    }
                }
                if hasH {
                    ForEach([AlarmKind.humidityHigh, .humidityLow], id: \.self) { k in
                        let v = st[alarm: k].threshold
                        if d.humDomain.contains(v) {
                            RuleMark(y: .value("Limit", d.humToTempAxis(v))).foregroundStyle(Color.humidity.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 0.7, dash: [4, 3]))
                        }
                    }
                }
            }
            ForEach(session.marks.filter { d.domain.contains($0.date) }) { m in
                RuleMark(x: .value("Mark", m.date)).foregroundStyle(.orange.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 0.8))
            }
        }
        .chartXScale(domain: d.domain)
        .chartYScale(domain: d.tempDomain)
        .chartYAxis {
            AxisMarks(position: .leading) { v in
                AxisGridLine()
                AxisValueLabel { if let x = v.as(Double.self) { Text(String(format: "%.1f", x)).font(.system(size: 8)).foregroundStyle(Color.temperature) } }
            }
            if hasH {
                AxisMarks(position: .trailing) { v in
                    AxisValueLabel { if let x = v.as(Double.self) { Text(String(format: "%.0f", d.tempAxisToHum(x))).font(.system(size: 8)).foregroundStyle(Color.humidity) } }
                }
            }
        }
        .chartXAxis { AxisMarks { _ in AxisGridLine(); AxisValueLabel().font(.system(size: 8)) } }
        .chartYAxisLabel(position: .leading) { Text(unit.symbol).font(.system(size: 8)).foregroundStyle(Color.temperature) }
        .chartYAxisLabel(position: .trailing) { if hasH { Text("%RH").font(.system(size: 8)).foregroundStyle(Color.humidity) } }
    }
}

private struct KV: View {
    let k: String, v: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(k).foregroundStyle(.gray).frame(width: 110, alignment: .leading)
            Text(v).fontWeight(.medium)
            Spacer(minLength: 0)
        }
    }
}

struct ReportFirstPage: View {
    let session: LoggerSession
    let readings: [Reading]
    let window: ClosedRange<Date>?
    let prefs: Preferences

    var body: some View {
        let u = prefs.displayUnit
        let st = Statistics.summarize(readings)
        let snap = session.snapshot
        let set = session.settings
        let hasH = !session.hasTemperatureOnly
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Temperature & Humidity Report").font(.system(size: 18, weight: .bold))
                Spacer()
                Text("Generated \(Fmt.dateTimeShort.string(from: Date()))").font(.system(size: 8)).foregroundStyle(.gray)
            }
            Text(session.name).font(.system(size: 11)).foregroundStyle(.gray)
            Divider()
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Logger").font(.system(size: 10, weight: .bold))
                    KV(k: "Model", v: snap?.info.model ?? "–")
                    KV(k: "Serial number", v: snap?.info.serialNumber ?? "–")
                    KV(k: "Description", v: set.deviceDescription.isEmpty ? "–" : set.deviceDescription)
                    KV(k: "Logger ID", v: "\(set.deviceID)")
                    KV(k: "Time zone", v: "UTC\(set.timeZoneOffsetHours >= 0 ? "+" : "")\(set.timeZoneOffsetHours)")
                    KV(k: "Calibration", v: String(format: "%+.1f °C / %+.1f %%RH", set.temperatureAdjust, set.humidityAdjust))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Record").font(.system(size: 10, weight: .bold))
                    KV(k: "First reading", v: Fmt.date(readings.first?.date))
                    KV(k: "Last reading", v: Fmt.date(readings.last?.date))
                    KV(k: "Duration", v: Formatters.duration((readings.last?.date ?? Date()).timeIntervalSince(readings.first?.date ?? Date())))
                    KV(k: "Readings", v: "\(readings.count)" + (window != nil ? " (selected range of \(session.readings.count))" : ""))
                    KV(k: "Interval", v: Formatters.duration(session.intervalSeconds))
                    KV(k: "Start mode / delay", v: "\(snap?.report.startMode.shortName ?? set.startMode.shortName) / \(set.startDelayMinutes) min")
                }
            }
            .font(.system(size: 9))

            Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 3) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    Text("Minimum").bold(); Text("Maximum").bold(); Text("Average").bold(); Text("Std. dev.").bold(); Text("MKT").bold()
                }
                GridRow {
                    Text("Temperature").foregroundStyle(Color.temperature).gridColumnAlignment(.leading)
                    Text(Fmt.temp(st.minTemperature, u, decimals: 2)); Text(Fmt.temp(st.maxTemperature, u, decimals: 2))
                    Text(Fmt.temp(st.avgTemperature, u, decimals: 2)); Text(String(format: "%.2f", u.deltaFromCelsius(st.stdDevTemperature)))
                    Text(Fmt.temp(st.mkt, u, decimals: 2))
                }
                if hasH {
                    GridRow {
                        Text("Humidity").foregroundStyle(Color.humidity).gridColumnAlignment(.leading)
                        Text(Fmt.hum(st.minHumidity)); Text(Fmt.hum(st.maxHumidity)); Text(Fmt.hum(st.avgHumidity))
                        Text(String(format: "%.1f", st.stdDevHumidity)); Text("")
                    }
                }
            }
            .font(.system(size: 9))
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 4).stroke(Color.gray.opacity(0.4)))

            ReportChart(session: session, readings: readings, window: window, prefs: prefs)
                .frame(height: 260)

            Text("Alarms").font(.system(size: 10, weight: .bold))
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                GridRow {
                    Text("Alarm").bold(); Text("Threshold").bold(); Text("Mode").bold(); Text("Delay").bold()
                    Text("Events").bold(); Text("Time outside").bold(); Text("Status").bold()
                }
                ForEach(session.alarmResults.filter { hasH || $0.kind.isTemperature }) { a in
                    GridRow {
                        Text(a.kind.name)
                        Text(a.kind.isTemperature ? Fmt.temp(a.setting.threshold, u) : Fmt.hum(a.setting.threshold))
                        Text(a.setting.mode.name)
                        Text(Formatters.duration(a.setting.delaySeconds))
                        Text("\(a.count)")
                        Text(Formatters.duration(a.durationSeconds))
                        Text(a.triggered ? "ALARM" : "OK").bold().foregroundStyle(a.triggered ? .red : .green)
                    }
                }
            }
            .font(.system(size: 9))

            if !session.marks.isEmpty {
                Text("Marks").font(.system(size: 10, weight: .bold))
                ForEach(Array(session.marks.enumerated()), id: \.offset) { i, m in
                    Text("\(i + 1).  \(Fmt.date(m.date))   \(Fmt.temp(m.temperature, u))   \(hasH ? Fmt.hum(m.humidity) : "")").font(.system(size: 9))
                }
            }
            if !session.notes.isEmpty {
                Text("Notes").font(.system(size: 10, weight: .bold))
                Text(session.notes).font(.system(size: 9))
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 36)
        .padding(.top, 34)
        .padding(.bottom, 36)
    }
}

struct ReportTablePage: View {
    let session: LoggerSession
    let rows: [Reading]
    let unit: TemperatureUnit
    let page: Int
    let rowsPerColumn: Int

    var body: some View {
        let cols = stride(from: 0, to: rows.count, by: rowsPerColumn).map { Array(rows[$0..<min($0 + rowsPerColumn, rows.count)]) }
        let hasH = !session.hasTemperatureOnly
        VStack(alignment: .leading, spacing: 8) {
            Text("Readings").font(.system(size: 12, weight: .bold))
            HStack(alignment: .top, spacing: 24) {
                ForEach(Array(cols.enumerated()), id: \.offset) { _, col in
                    Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 1.5) {
                        GridRow {
                            Text("No.").bold(); Text("Date & time").bold().gridColumnAlignment(.leading)
                            Text(unit.symbol).bold(); if hasH { Text("%RH").bold() }
                        }
                        ForEach(col) { r in
                            GridRow {
                                Text("\(r.index + 1)").foregroundStyle(.gray)
                                Text(Fmt.dateTime.string(from: r.date))
                                Text(Fmt.tempValue(r.temperature, unit, decimals: 2))
                                if hasH { Text(String(format: "%.1f", r.humidity)) }
                            }
                        }
                    }
                }
            }
            .font(.system(size: 7.5).monospacedDigit())
            Spacer(minLength: 0)
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 36)
        .padding(.top, 34)
    }
}
