import AppKit
import LoggerKit
import SwiftUI

/// End-to-end self test, started with `--selftest <output folder>`.
/// Drives the same AppModel functions the buttons use, against the connected logger,
/// captures every window (sheets included) to PNG and writes a report. Restores what it changes.
@MainActor
enum SelfTest {
    static var outDir: URL?
    private static var lines: [String] = []
    private static var failures = 0

    static func startIfRequested(_ app: AppModel) {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--selftest"), i + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: args[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        outDir = dir
        Task { await run(app) }
    }

    private static func log(_ s: String) {
        lines.append(s)
        print(s)
        if let d = outDir { try? lines.joined(separator: "\n").write(to: d.appendingPathComponent("selftest.txt"), atomically: true, encoding: .utf8) }
    }

    private static func check(_ ok: Bool, _ what: String) {
        if !ok { failures += 1 }
        log((ok ? "PASS  " : "FAIL  ") + what)
    }

    private static func wait(_ seconds: Double, until cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return cond()
    }

    static func capture(_ name: String) {
        guard let dir = outDir else { return }
        var n = 0
        for w in NSApp.windows where w.isVisible && w.frame.width > 200 {
            guard let v = w.contentView?.superview ?? w.contentView else { continue }
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: rep)
            let suffix = w.sheetParent != nil ? "-sheet" : (n == 0 ? "" : "-\(n)")
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("\(name)\(suffix).png"))
            }
            n += 1
        }
    }

    static func run(_ app: AppModel) async {
        let t0 = Date()
        log("UNI-T UT330 THC Logger self test – \(Fmt.date(Date()))")
        try? await Task.sleep(for: .seconds(1))

        // 1. Connection + automatic download
        check(await wait(10) { app.devicePresent }, "logger detected over USB")
        check(await wait(15) { app.snapshot != nil }, "status read (snapshot)")
        guard let snap0 = app.snapshot else { return finish(app, t0) }
        log("      \(snap0.info.model) S/N \(snap0.info.serialNumber), \(snap0.report.count) readings, \(snap0.report.status.name)")
        check(await wait(30) { app.deviceSession != nil && app.busy == nil }, "automatic download finished")
        let s = app.deviceSession
        check((s?.readings.count ?? 0) >= snap0.report.count, "downloaded all readings (\(s?.readings.count ?? 0) ≥ \(snap0.report.count))")
        if let s {
            let gaps = zip(s.readings, s.readings.dropFirst()).filter { abs($1.date.timeIntervalSince($0.date) - Double(s.intervalSeconds)) > 0.5 }.count
            check(gaps == 0, "readings evenly spaced (\(s.intervalSeconds) s), \(gaps) gaps")
            check(app.sessions.contains { $0.id == s.id }, "record saved in History")
        }
        try? await Task.sleep(for: .seconds(1.5))
        capture("01-device")

        // 2. Live update
        let before = app.deviceSession?.readings.count ?? 0
        let liveOK = await wait(Double(max(app.snapshot?.settings.intervalSeconds ?? 10, 10)) + Double(app.prefs.livePollSeconds) + 8) {
            (app.deviceSession?.readings.count ?? 0) > before
        }
        check(!(app.snapshot?.report.status.isRecording ?? false) || liveOK, "live update added new readings (\(before) → \(app.deviceSession?.readings.count ?? 0))")

        // 3. Manual download (button) – measures speed
        let td = Date()
        await app.download()
        check(app.deviceSession != nil && app.alert == nil, "manual Download (\(String(format: "%.2f", Date().timeIntervalSince(td))) s)")

        // 4. Parameters sheet
        app.showParameters = true
        try? await Task.sleep(for: .seconds(2))
        capture("02-parameters")
        app.showParameters = false
        try? await Task.sleep(for: .seconds(1))

        // 5. Write parameters (the same call the sheet's Write button makes) and restore
        if let orig = app.snapshot?.settings {
            var x = orig
            x.deviceDescription = "Selftest \(Fmt.time.string(from: Date()).replacingOccurrences(of: ":", with: ""))"
            x.deviceID = (orig.deviceID + 1) % 256
            x[alarm: .humidityHigh].threshold = 77.5
            x[alarm: .temperatureLow].delaySeconds = 125
            x.temperatureAdjust = 0.3
            let ok = await app.writeSettings(x)
            if let a = app.alert { log("      alert: \(a.title) – \(a.message)") }
            let r = app.snapshot?.settings
            check(ok && r?.deviceDescription == x.deviceDescription && r?.deviceID == x.deviceID
                  && r?[alarm: .humidityHigh].threshold == 77.5 && r?[alarm: .temperatureLow].delaySeconds == 125
                  && r?.temperatureAdjust == 0.3, "write parameters + read back (description, ID, alarm threshold & delay, calibration)")
            check(app.snapshot?.report.status.isRecording == snap0.report.status.isRecording, "recording not interrupted by writing parameters")
            let ok2 = await app.writeSettings(orig)
            if let a = app.alert { log("      alert: \(a.title) – \(a.message)") }
            check(ok2 && app.snapshot?.settings.deviceDescription == orig.deviceDescription, "original parameters restored")
            app.alert = nil
        }

        // 6. Clock sync
        await app.syncClock(silent: true)
        if let sn = app.snapshot, let dt = sn.info.deviceTime {
            let drift = dt.timeIntervalSince(sn.readAt)
            check(abs(drift) <= 2, "clock synchronised (drift \(String(format: "%.1f", drift)) s)")
            check(sn.settings.timeZoneOffsetHours == TimeZone.current.secondsFromGMT() / 3600, "time zone set to this Mac's (UTC\(sn.settings.timeZoneOffsetHours))")
        }

        // 7. Exports (whole record + visible range)
        if let s = app.deviceSession, let dir = outDir {
            for f in ExportFormat.allCases {
                do {
                    let d = try await Exporting.make(f, session: s, window: nil, prefs: app.prefs)
                    let url = dir.appendingPathComponent("export.\(f.ext)")
                    try d.write(to: url)
                    check(d.count > 200, "export \(f.rawValue) (\(d.count) bytes)")
                } catch { check(false, "export \(f.rawValue): \(error)") }
            }
            if let first = s.readings.first, let last = s.readings.last {
                let mid = first.date.addingTimeInterval(last.date.timeIntervalSince(first.date) / 2)
                let w = mid...last.date
                let d = (try? await Exporting.make(.csv, session: s, window: w, prefs: app.prefs)) ?? Data()
                try? d.write(to: dir.appendingPathComponent("export-range.csv"))
                let rows = String(decoding: d, as: UTF8.self).components(separatedBy: "\r\n").filter { !$0.isEmpty }.count
                check(rows > 2 && rows < s.readings.count, "export visible range only (\(rows) lines)")
                let pdf = (try? await ReportRenderer.pdf(s, window: w, prefs: app.prefs)) ?? Data()
                try? pdf.write(to: dir.appendingPathComponent("export-range.pdf"))
            }
            // Re-import the exported CSV
            do {
                let imp = try CSVImporter.load(url: dir.appendingPathComponent("export.csv"))
                check(imp.readings.count == s.readings.count, "re-import exported CSV (\(imp.readings.count) readings)")
            } catch { check(false, "re-import exported CSV: \(error)") }
        }

        // 8. Logger drive files
        check(await wait(10) { !app.driveFiles.isEmpty }, "logger USB drive files listed (\(app.driveFiles.count))")

        // 9. History entry view
        if let first = app.sessions.first {
            app.selection = .session(first.id)
            app.loadSession(first.id)
            try? await Task.sleep(for: .seconds(2))
            check(app.openSession?.id == first.id, "open History record")
            capture("03-history")
        }
        app.selection = .device

        // 10. Demo mode (with --demo-full: 64 000 readings, measures speed)
        let tDemo = Date()
        app.enableDemo(true)
        check(await wait(20) { app.deviceSession != nil && app.busy == nil }, "demo logger works (\(app.deviceSession?.readings.count ?? 0) readings)")
        log(String(format: "      demo connect + download: %.2f s", Date().timeIntervalSince(tDemo)))
        if let ds = app.deviceSession {
            let tc = Date()
            _ = ChartData.make(ds, window: nil, unit: .celsius, thresholds: true, dew: true)
            let full = Date().timeIntervalSince(tc)
            let tz = Date()
            if let f = ds.readings.first?.date {
                _ = ChartData.make(ds, window: f...f.addingTimeInterval(86_400), unit: .celsius, thresholds: true, dew: true)
            }
            let zoom = Date().timeIntervalSince(tz)
            check(full < 0.25 && zoom < 0.25, String(format: "chart data for %d readings: whole %.0f ms, 1-day zoom %.0f ms", ds.readings.count, full * 1000, zoom * 1000))
            // Main thread responsiveness while the window shows the large record.
            var worst = 0.0
            for _ in 0..<20 {
                let a = Date()
                try? await Task.sleep(for: .milliseconds(50))
                worst = max(worst, Date().timeIntervalSince(a) - 0.05)
            }
            check(worst < 0.25, String(format: "UI stays responsive (worst main-thread stall %.0f ms)", worst * 1000))
            // Export speed for the large record.
            for f in [ExportFormat.csv, .xlsx, .pdf] {
                let te = Date()
                let probe = Task { @MainActor () -> Double in
                    var w = 0.0
                    while !Task.isCancelled {
                        let a = Date()
                        try? await Task.sleep(for: .milliseconds(20))
                        w = max(w, Date().timeIntervalSince(a) - 0.02)
                    }
                    return w
                }
                let d = (try? await Exporting.make(f, session: ds, window: nil, prefs: app.prefs)) ?? Data()
                let secs = Date().timeIntervalSince(te)
                probe.cancel()
                let stall = await probe.value
                check(d.count > 1000 && stall < 0.5, String(format: "export %@ of %d readings: %.1f s, %d kB, worst UI stall %.0f ms", f.rawValue, ds.readings.count, secs, d.count / 1024, stall * 1000))
                if f == .pdf, let dir = outDir { try? d.write(to: dir.appendingPathComponent("demo-full.pdf")) }
            }
        }
        try? await Task.sleep(for: .seconds(2))
        capture("04-demo")
        app.enableDemo(false)
        _ = await wait(15) { app.snapshot != nil }

        finish(app, t0)
    }

    private static func finish(_ app: AppModel, _ t0: Date) {
        log(String(format: "\n%@ – %d failure(s), %.1f s", failures == 0 ? "ALL PASSED" : "FAILED", failures, Date().timeIntervalSince(t0)))
        if CommandLine.arguments.contains("--quit-after") { NSApp.terminate(nil) }
    }
}
