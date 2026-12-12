import Foundation
import LoggerKit

// Hardware integration test for the real UT330THC.
// Usage: hwtest read | full | restore | start | stop | speed

let df: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f }()
func d(_ x: Date?) -> String { x.map { df.string(from: $0) } ?? "–" }

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "  ✅ \(what)" : "  ❌ \(what)")
    if !ok { failures += 1 }
}

func describe(_ s: DeviceSnapshot) {
    print("Model \(s.info.model)  SN \(s.info.serialNumber)  USB \(s.info.usbSerial ?? "-")")
    print("Device clock \(d(s.info.deviceTime))  (Mac \(d(Date())))  setting time \(d(s.info.settingTime))")
    let st = s.settings
    print("Settings: unit \(st.unit.symbol) lang \(st.reportLanguage.name) id \(st.deviceID) desc '\(st.deviceDescription)' tz \(st.timeZoneOffsetHours)")
    print("  interval \(st.intervalSeconds)s delay \(st.startDelayMinutes)min mode \(st.recordingMode.shortName) start \(st.startMode.shortName) sched \(d(st.scheduledStart)) stopKey \(st.stopWithKey)")
    print("  adjust T \(st.temperatureAdjust) H \(st.humidityAdjust)")
    for k in AlarmKind.allCases { let a = st[alarm: k]; print("  \(k.shortName) \(a.threshold) \(a.mode.name) delay \(a.delaySeconds)s") }
    let r = s.report
    print("Report: \(r.status.name) count \(r.count) start \(d(r.startTime)) stop \(d(r.stopTime)) eff.stop \(d(r.effectiveStopTime)) interval \(r.intervalSeconds)")
    print("  T max \(r.maxTemperature) min \(r.minTemperature) avg \(r.avgTemperature) MKT \(r.mkt)  H max \(r.maxHumidity) min \(r.minHumidity) avg \(r.avgHumidity)")
    for a in s.alarms { print("  alarm \(a.kind.shortName) \(a.setting.threshold): \(a.triggered ? "ALARM" : "ok") count \(a.count) dur \(a.durationSeconds)s") }
    print("Marks: \(s.marks.count)")
    for m in s.marks { print("  \(d(m.date)) \(m.temperature) \(m.humidity)") }
}

let args = CommandLine.arguments.dropFirst()
let mode = args.first ?? "read"
do {
    let c = try LoggerClient.openUSB()
    defer { c.close() }
    if args.contains("-v") { c.log = { print("    \($0)") } }
    switch mode {
    case "read":
        let t0 = Date()
        let s = try c.readSnapshot()
        print(String(format: "snapshot read in %.3f s", Date().timeIntervalSince(t0)))
        describe(s)
        let t1 = Date()
        let rd = try c.downloadReadings(report: s.report)
        print(String(format: "downloaded %d readings in %.3f s", rd.count, Date().timeIntervalSince(t1)))
        if let f = rd.first, let l = rd.last { print("  first \(d(f.date)) \(f.temperature) \(f.humidity)   last \(d(l.date)) \(l.temperature) \(l.humidity)") }
        let st = Statistics.summarize(rd)
        print("  local stats: Tmax \(st.maxTemperature) Tmin \(st.minTemperature) avg \(String(format: "%.2f", st.avgTemperature)) MKT \(String(format: "%.2f", st.mkt)) Hmax \(st.maxHumidity) Hmin \(st.minHumidity)")
        check(abs(rd.count - s.report.count) <= 1, "sample count matches report (\(rd.count) vs \(s.report.count))")
        check(abs(st.maxTemperature - s.report.maxTemperature) < 0.02 || rd.count != s.report.count, "max temperature matches logger")
        check(abs(st.mkt - s.report.mkt) < 0.1 || rd.count != s.report.count, "MKT matches logger (\(String(format: "%.2f", st.mkt)) vs \(s.report.mkt))")
    case "speed":
        let s = try c.readReport()
        var times: [Double] = []
        for _ in 0..<5 { let t = Date(); _ = try c.downloadReadings(report: s); times.append(Date().timeIntervalSince(t)) }
        print("download times:", times.map { String(format: "%.3f", $0) })
        let t = Date(); for _ in 0..<50 { _ = try c.readReport() }
        print(String(format: "50 report reads: %.3f s", Date().timeIntervalSince(t)))
    case "stop":
        try c.stopRecording()
        describe(try c.readSnapshot())
    case "start":
        try c.startRecordingNow()
        print("start scheduled")
    case "sync":
        try c.syncClock(to: Date(), timeZoneOffsetHours: TimeZone.current.secondsFromGMT() / 3600)
        describe(try c.readSnapshot())
    case "restore":
        // Sensible everyday settings: 60 s, normal mode, start with the ▶ key, factory alarm limits,
        // no calibration offset, Mac time zone. Stops a running recording first.
        var st = LoggerSettings()
        st.intervalSeconds = 60
        st.timeZoneOffsetHours = TimeZone.current.secondsFromGMT() / 3600
        if try c.readReport().status.isRecording { try c.stopRecording() }
        let r = try c.writeSettings(st, syncClock: true, now: Date())
        print(r.mismatches.isEmpty ? "restored (serial channel: \(r.usedSerialChannel))" : "MISMATCHES: \(r.mismatches)")
        describe(try c.readSnapshot())
    default:
        print("unknown mode")
    }
} catch {
    print("ERROR: \(error)")
    exit(2)
}
print(failures == 0 ? "RESULT: PASS" : "RESULT: \(failures) FAILURE(S)")
exit(failures == 0 ? 0 : 1)
