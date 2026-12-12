import Foundation
import Testing
@testable import LoggerKit

/// A controllable clock for the simulator.
final class FakeClock: @unchecked Sendable {
    var t: Date
    init(_ t: Date) { self.t = t }
    func advance(_ s: TimeInterval) { t = t.addingTimeInterval(s) }
}

func makeLogger(_ clock: FakeClock) -> VirtualLogger {
    let v = VirtualLogger()
    v.calendar = utc
    v.now = { clock.t }
    return v
}

@Suite struct ClientTests {
    @Test func snapshotOfFreshLogger() throws {
        let clock = FakeClock(date(2026, 1, 1, 12, 0, 0))
        let v = makeLogger(clock)
        let c = v.makeClient()
        let s = try c.readSnapshot()
        #expect(s.info.serialNumber == "C000DEMO01")
        #expect(s.report.count == 0)
        #expect(s.report.status == .idle)
        #expect(s.alarms.count == 4)
        #expect(s.settings == v.settings)
    }

    @Test(arguments: [true, false])
    func writeSettingsRoundTrip(serial: Bool) throws {
        let clock = FakeClock(date(2026, 1, 1, 12, 0, 0))
        let v = makeLogger(clock)
        let c = v.makeClient(withSerial: serial)
        var s = LoggerSettings()
        s.unit = .fahrenheit
        s.reportLanguage = .chinese
        s.deviceID = 255
        s.deviceDescription = "Cellar #2"
        s.timeZoneOffsetHours = serial ? -5 : v.settings.timeZoneOffsetHours
        s[alarm: .temperatureHigh] = AlarmSetting(mode: .accumulate, threshold: 69.9, delaySeconds: 36_000)
        s[alarm: .temperatureLow] = AlarmSetting(mode: .single, threshold: -29.5, delaySeconds: 3_725)
        s[alarm: .humidityHigh] = AlarmSetting(mode: .single, threshold: 99.9, delaySeconds: 10)
        s[alarm: .humidityLow] = AlarmSetting(mode: .accumulate, threshold: 0.5, delaySeconds: 0)
        s.temperatureAdjust = -6
        s.humidityAdjust = 2.5
        s.recordingMode = .circulatory
        s.intervalSeconds = 86_400
        s.startDelayMinutes = 240
        s.startMode = .software
        s.stopWithKey = false
        let r = try c.writeSettings(s, now: clock.t)
        #expect(r.usedSerialChannel == serial)
        #expect(r.mismatches.isEmpty, "\(r.mismatches)")
        #expect(LoggerClient.differences(s, r.settings, includeTimeZone: serial).isEmpty)
        // Clock synchronised.
        let (dev, _) = try c.deviceClock()
        #expect(abs((dev ?? .distantPast).timeIntervalSince(clock.t)) < 1.5)
    }

    @Test func invalidSettingsAreRefusedBeforeTouchingTheLogger() {
        let clock = FakeClock(date(2026, 1, 1, 12, 0, 0))
        let v = makeLogger(clock)
        let c = v.makeClient()
        var s = LoggerSettings()
        s.intervalSeconds = 7
        s[alarm: .temperatureLow].threshold = 50
        s.startMode = .scheduled
        s.scheduledStart = clock.t.addingTimeInterval(-60)
        #expect(throws: LoggerError.self) { try c.writeSettings(s, now: clock.t) }
        #expect(s.validationErrors(now: clock.t).count == 4)
        #expect(v.commandLog.isEmpty)
    }

    @Test func startNowRecordStopAndDownload() throws {
        let clock = FakeClock(date(2026, 3, 1, 8, 0, 0))
        let v = makeLogger(clock)
        let c = v.makeClient()
        var s = LoggerSettings()
        s.intervalSeconds = 10
        _ = try c.writeSettings(s, now: clock.t)
        try c.startRecordingNow(leadSeconds: 3)
        #expect(try c.readReport().status == .idle)
        clock.advance(3)
        #expect(try c.readReport().status == .recording)
        clock.advance(10 * 2999) // 3000 samples → 3 pages
        let rep = try c.readReport()
        #expect(rep.count == 3000)
        var progress: [Double] = []
        let rd = try c.downloadReadings(report: rep) { progress.append($0); return true }
        #expect(rd.count == 3000)
        #expect(progress == [1.0 / 3, 2.0 / 3, 1])
        #expect(rd.first?.date == date(2026, 3, 1, 8, 0, 3))
        #expect(rd.last?.date == date(2026, 3, 1, 8, 0, 3).addingTimeInterval(29_990))
        #expect(rd.map(\.index) == Array(0..<3000))
        // Readings agree with the logger's own statistics.
        let st = Statistics.summarize(rd)
        #expect(abs(st.maxTemperature - rep.maxTemperature) < 0.006)
        #expect(abs(st.mkt - rep.mkt) < 0.006)
        // Incremental (live) download.
        clock.advance(25)
        let rep2 = try c.readReport()
        let tail = try c.downloadTail(report: rep2, fromIndex: rd.count)
        #expect(tail.map(\.index) == [3000, 3001])
        #expect(tail.first?.date == rd.last!.date.addingTimeInterval(10))
        // Stop.
        try c.stopRecording()
        let rep3 = try c.readReport()
        #expect(rep3.status == .stoppedBySoftware)
        clock.advance(600)
        #expect(try c.readReport().count == rep3.count)
    }

    /// Regression: a logger started by a schedule that has already fired must still accept
    /// parameter changes, and writing them must not re-arm the schedule (which would erase the record).
    @Test(arguments: [true, false])
    func editingWhileRecordingFromPastSchedule(serial: Bool) throws {
        let clock = FakeClock(date(2026, 3, 1, 8, 0, 0))
        let v = makeLogger(clock)
        let c = v.makeClient(withSerial: serial)
        var s = LoggerSettings()
        s.intervalSeconds = 10
        s.startMode = .scheduled
        s.scheduledStart = date(2026, 3, 1, 8, 1, 0)
        _ = try c.writeSettings(s, now: clock.t)
        clock.advance(60 + 10 * 99)
        let rep = try c.readReport()
        #expect(rep.status == .recording)
        #expect(rep.count == 100)
        // Read the settings back (schedule now lies in the past) and change only the description.
        var cur = try c.readSettings().settings
        #expect(cur.startMode == .scheduled)
        #expect(cur.scheduledStart == date(2026, 3, 1, 8, 1, 0))
        cur.deviceDescription = "Cold room"
        let r = try c.writeSettings(cur, now: clock.t)
        #expect(r.mismatches.isEmpty)
        #expect(r.settings.deviceDescription == "Cold room")
        clock.advance(100)
        let rep2 = try c.readReport()
        #expect(rep2.status == .recording)
        #expect(rep2.count == 110)
        #expect(rep2.startTime == rep.startTime)
        // A new past schedule is still refused.
        cur.scheduledStart = date(2026, 3, 1, 8, 5, 0)
        #expect(throws: LoggerError.self) { try c.writeSettings(cur, now: clock.t) }
    }

    @Test func downloadCanBeCancelled() throws {
        let clock = FakeClock(date(2026, 3, 1, 8, 0, 0))
        let v = makeLogger(clock)
        v.pressStartKey()
        clock.advance(Double(60 * 5000))
        let c = v.makeClient()
        let rep = try c.readReport()
        #expect(throws: CancellationError.self) { try c.downloadReadings(report: rep) { $0 < 0.5 } }
    }

    @Test func memoryFullInNormalModeAndWrapInCirculatory() throws {
        let clock = FakeClock(date(2026, 3, 1, 8, 0, 0))
        let v = makeLogger(clock)
        v.capacity = 2048
        v.settings.intervalSeconds = 10
        v.pressStartKey()
        clock.advance(10 * 5000)
        let c = v.makeClient()
        let r = try c.readReport()
        #expect(r.count == 2048 && r.status == .memoryFull)
        #expect(try c.downloadReadings(report: r).count == 2048)

        let v2 = makeLogger(clock)
        v2.capacity = 2048
        v2.settings.intervalSeconds = 10
        v2.settings.recordingMode = .circulatory
        v2.pressStartKey()
        clock.advance(10 * 5000)
        let r2 = try v2.makeClient().readReport()
        #expect(r2.count == 2048 && r2.status == .recording)
    }

    @Test func keyStopRespectsStopWithKey() {
        let clock = FakeClock(date(2026, 3, 1, 8, 0, 0))
        let v = makeLogger(clock)
        v.settings.stopWithKey = false
        v.pressStartKey()
        clock.advance(120)
        v.pressStopKey()
        #expect(v.status == .recording)
        v.settings.stopWithKey = true
        v.pressStopKey()
        #expect(v.status == .stoppedByKey)
    }

    @Test func softwareStartBeginsOnUnplug() {
        let clock = FakeClock(date(2026, 3, 1, 8, 0, 0))
        let v = makeLogger(clock)
        v.settings.startMode = .software
        v.unplug()
        #expect(v.status == .recording)
    }

    @Test func marksAreReported() throws {
        let clock = FakeClock(date(2026, 3, 1, 8, 0, 0))
        let v = makeLogger(clock)
        v.pressStartKey()
        clock.advance(600)
        v.addMark()
        clock.advance(600)
        v.addMark()
        let m = try v.makeClient().readMarks()
        #expect(m.count == 2)
        #expect(m[0].date == date(2026, 3, 1, 8, 10, 0))
    }
}

@Suite struct StatisticsTests {
    @Test func mktOfConstantIsThatConstant() {
        #expect(abs(Statistics.mkt([25, 25, 25]) - 25) < 1e-9)
    }

    @Test func mktMatchesLoggerOnRealData() throws {
        let url = try #require(Bundle.module.url(forResource: "page_167", withExtension: "bin", subdirectory: "Fixtures"))
        let p = try VendorProtocol.parseDataPage([UInt8](Data(contentsOf: url)))
        // The logger reported MKT 50.10 °C and mean 49.60 °C over the first 138 samples of this record.
        // The firmware uses an approximation (it can even report an MKT below the mean), so we use the
        // standard USP <1079> formula and only require it to be close and mathematically consistent.
        let mkt = Statistics.mkt(p.samples.prefix(138).map(\.t))
        let avg = p.samples.prefix(138).map(\.t).reduce(0, +) / 138
        #expect(abs(avg - 49.60) < 0.01)
        #expect(mkt >= avg)
        #expect(abs(mkt - 50.10) < 0.2, "MKT \(mkt)")
    }

    @Test func summary() {
        let base = date(2026, 1, 1, 0, 0, 0)
        let r = [(20.0, 50.0), (22.0, 40.0), (18.0, 60.0)].enumerated().map { Reading(index: $0.offset, date: base.addingTimeInterval(Double($0.offset * 60)), temperature: $0.element.0, humidity: $0.element.1) }
        let s = Statistics.summarize(r)
        #expect(s.count == 3 && s.minTemperature == 18 && s.maxTemperature == 22 && s.avgTemperature == 20)
        #expect(s.minHumidity == 40 && s.maxHumidity == 60 && s.avgHumidity == 50)
        #expect(s.maxTemperatureDate == base.addingTimeInterval(60))
        #expect(s.duration == 120)
        #expect(Statistics.summarize([Reading]()) == .empty)
    }

    @Test func dewPoint() {
        #expect(abs(Statistics.dewPoint(temperature: 20, humidity: 50) - 9.26) < 0.05)
        #expect(abs(Statistics.dewPoint(temperature: 25, humidity: 100) - 25) < 0.01)
    }

    @Test func alarmEvaluationSingleAndAccumulate() {
        let base = date(2026, 1, 1, 0, 0, 0)
        let temps: [Double] = [20, 41, 42, 20, 43, 20, 20, 44, 45, 46]
        let r = temps.enumerated().map { Reading(index: $0.offset, date: base.addingTimeInterval(Double($0.offset * 60)), temperature: $0.element, humidity: 50) }
        var s = LoggerSettings()
        s[alarm: .temperatureHigh] = AlarmSetting(mode: .single, threshold: 40, delaySeconds: 120)
        var a = AlarmEvaluator.evaluate(r, settings: s, intervalSeconds: 60)
        #expect(a[0].count == 2) // runs of 2 and 3 samples reach 120 s, the single sample does not
        #expect(a[0].durationSeconds == 6 * 60)
        #expect(a[0].triggered)
        s[alarm: .temperatureHigh] = AlarmSetting(mode: .accumulate, threshold: 40, delaySeconds: 300)
        a = AlarmEvaluator.evaluate(r, settings: s, intervalSeconds: 60)
        #expect(a[0].count == 1)
        s[alarm: .temperatureHigh] = AlarmSetting(mode: .accumulate, threshold: 40, delaySeconds: 600)
        a = AlarmEvaluator.evaluate(r, settings: s, intervalSeconds: 60)
        #expect(a[0].count == 0 && !a[0].triggered)
        #expect(!a[1].triggered && !a[2].triggered)
    }

    @Test func downsamplingKeepsExtremes() {
        let base = date(2026, 1, 1, 0, 0, 0)
        var r = (0..<64_000).map { Reading(index: $0, date: base.addingTimeInterval(Double($0 * 10)), temperature: 20 + sin(Double($0) / 500), humidity: 50) }
        r[31_234].temperature = 99
        r[50_001].temperature = -29
        let pts = Downsampler.minMax(r[...], value: \.temperature, maxPoints: 1200)
        #expect(pts.count <= 1200)
        #expect(pts.contains { $0.value == 99 && $0.id == 31_234 })
        #expect(pts.contains { $0.value == -29 })
        #expect(zip(pts, pts.dropFirst()).allSatisfy { $0.date <= $1.date })
        let few = Downsampler.minMax(r[0..<100], value: \.temperature, maxPoints: 1200)
        #expect(few.count == 100)
    }
}

@Suite struct ExportImportTests {
    func session() -> LoggerSession {
        let base = date(2026, 1, 1, 10, 0, 0)
        let r = (0..<50).map { Reading(index: $0, date: base.addingTimeInterval(Double($0 * 60)), temperature: 20 + Double($0) / 10, humidity: 40 + Double($0 % 7)) }
        return LoggerSession(name: "Test", source: .demo, snapshot: nil, readings: r)
    }

    @Test func csvRoundTrip() throws {
        let s = session()
        var o = ExportOptions()
        o.dateFormat = "yyyy-MM-dd HH:mm:ss"
        o.includeDewPoint = true
        let csv = Exporter.csv(s, options: o)
        #expect(csv.hasPrefix("No.,Date Time,Temperature (°C),Humidity (%RH),Dew point (°C)\r\n"))
        let back = try CSVImporter.parse(text: csv)
        #expect(back.readings.count == 50)
        for (a, b) in zip(s.readings, back.readings) {
            #expect(abs(a.temperature - b.temperature) < 0.051)
            #expect(a.humidity == b.humidity)
        }
    }

    @Test func csvFahrenheitSemicolonDecimalComma() throws {
        var o = ExportOptions()
        o.unit = .fahrenheit
        o.separator = .semicolon
        o.decimalComma = true
        let csv = Exporter.csv(session(), options: o)
        #expect(csv.contains(";68,00;40,0"))
        let back = try CSVImporter.parse(text: csv)
        #expect(abs(back.readings[0].temperature - 20) < 0.03)
        #expect(back.readings[0].humidity == 40)
    }

    @Test func importDeviceCSV() throws {
        let url = try #require(Bundle.module.url(forResource: "device_2022", withExtension: "CSV", subdirectory: "Fixtures"))
        let s = try CSVImporter.load(url: url)
        #expect(s.readings.count == 138)
        #expect(s.readings[0].temperature == 29.0 && s.readings[0].humidity == 53.6)
        #expect(s.intervalSeconds == 60)
        #expect(s.readings.last!.date.timeIntervalSince(s.readings[0].date) == 137 * 60)
    }

    @Test func xlsxIsAValidZip() throws {
        let d = try Exporter.xlsx(session())
        #expect(d.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t-\(UUID()).xlsx")
        try d.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-tq", tmp.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(out.contains("No errors"))
    }

    @Test func xlsxKeepsTheLoggerResolution() throws {
        let r = [Reading(index: 0, date: date(2026, 7, 1, 12, 0, 0), temperature: 21.37, humidity: 45.6)]
        let d = try Exporter.xlsx(LoggerSession(name: "R", source: .demo, snapshot: nil, readings: r))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("r-\(UUID()).xlsx")
        try d.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", tmp.path, "xl/worksheets/sheet1.xml"]
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run(); p.waitUntilExit()
        let xml = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(xml.contains("<v>21.37</v>"))
        #expect(xml.contains("<v>45.6</v>"))
    }

    @Test func crc32() {
        #expect(ZipWriter.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
    }

    @Test func historyStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hist-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(directory: dir)
        var s = session()
        s.readings[3].temperature = -12.34
        try store.save(s)
        let list = store.list()
        #expect(list.count == 1 && list[0].count == 50 && list[0].name == "Test")
        let back = try store.load(s.id)
        #expect(back.readings == s.readings)
        var renamed = back
        renamed.name = "Renamed"
        try store.saveMeta(renamed)
        #expect(store.list()[0].name == "Renamed")
        try store.delete(s.id)
        #expect(store.list().isEmpty)
    }

    @Test func formatters() {
        #expect(Formatters.duration(0) == "0 s")
        #expect(Formatters.duration(7800) == "2 h 10 min")
        #expect(Formatters.duration(90061) == "1 d 1 h 1 min 1 s")
    }
}
