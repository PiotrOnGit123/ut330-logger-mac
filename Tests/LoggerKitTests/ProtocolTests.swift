import Foundation
import Testing
@testable import LoggerKit

func hexBytes(_ s: String) -> [UInt8] { s.split(separator: " ").map { UInt8($0, radix: 16)! } }
let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Date {
    utc.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
}

@Suite struct FrameTests {
    @Test func encodeMatchesOfficialSoftware() {
        // Captured from the official Windows software.
        #expect(Frame.encode([0x01, 0x00]) == hexBytes("5A A5 02 01 00 02 01"))
        #expect(Frame.encode([0xA1]) == hexBytes("5A A5 01 A1 A1 01"))
        #expect(Frame.encode([0x03, 0x00, 0x00, 0xDF] + [UInt8](repeating: 0, count: 12)) == hexBytes("5A A5 10 03 00 00 DF 00 00 00 00 00 00 00 00 00 00 00 00 F1 01"))
    }

    @Test func decodeWaitsForCompleteFrame() throws {
        let f = hexBytes("5A A5 03 E0 00 01 E3 01")
        #expect(try Frame.decode(Array(f.prefix(4))) == nil)
        let r = try #require(try Frame.decode(f))
        #expect(r.body == [0xE0, 0x00, 0x01])
    }

    @Test func decodeSkipsGarbage() throws {
        let r = try #require(try Frame.decode([0x00, 0x11] + hexBytes("5A A5 03 E2 00 07 EB 01")))
        #expect(r.body == [0xE2, 0x00, 0x07])
    }

    @Test func dateRoundTrip() {
        let d = date(2026, 12, 11, 19, 17, 50)
        #expect(Bytes.dateBytes(d, calendar: utc) == [26, 12, 11, 19, 17, 50])
        #expect(Bytes.date([26, 12, 11, 19, 17, 50], 0, calendar: utc) == d)
        #expect(Bytes.date([0x30, 0, 0, 0xFF, 0xFF, 0xFF], 0, calendar: utc) == nil)
    }
}

@Suite struct ParserTests {
    // Real answers recorded from a UT330THC.
    @Test func reportWhileRecording() throws {
        let body = Array(hexBytes("5A A5 28 B2 00 0A 00 00 00 0A 00 1A 0C 0B 13 12 34 16 01 08 0A 18 14 66 09 5A 09 61 09 8C 01 89 01 8A 01 5C 09 02 03 02 00 00 00 16 06")[3...])
        let r = try VendorProtocol.parseReport(body, calendar: utc)
        #expect(r.count == 10)
        #expect(r.startTime == date(2026, 12, 11, 19, 18, 52))
        #expect(r.maxTemperature == 24.06)
        #expect(r.minTemperature == 23.94)
        #expect(r.maxHumidity == 39.6)
        #expect(r.status == .recording)
        #expect(r.startMode == .scheduled)
        #expect(r.intervalSeconds == 10)
        // Stored stop time is stale while recording → computed from count × interval.
        #expect(r.effectiveStopTime == date(2026, 12, 11, 19, 20, 22))
    }

    @Test func reportOld2022Record() throws {
        let body = Array(hexBytes("5A A5 28 B2 00 8A 00 00 00 8A 00 16 01 08 08 06 28 16 01 08 0A 18 14 5F 14 51 0B 60 13 18 02 88 00 A8 00 92 13 00 03 0C 00 00 00 D6 06")[3...])
        let r = try VendorProtocol.parseReport(body, calendar: utc)
        #expect(r.count == 138)
        #expect(r.maxTemperature == 52.15)
        #expect(r.minTemperature == 28.97)
        #expect(r.avgTemperature == 49.6)
        #expect(r.minHumidity == 13.6)
        #expect(r.avgHumidity == 16.8)
        #expect(r.mkt == 50.1)
        #expect(r.startMode == .key)
        #expect(r.intervalSeconds == 60)
    }

    @Test func alarmResultsWithFirmwareQuirk() throws {
        // Full USB transfer (55 bytes): the length byte says 0x31 but 48 value bytes follow.
        let raw = hexBytes("5A A5 31 B4 00 01 01 01 01 00 00 00 00 00 00 00 00 01 00 00 00 00 00 01 00 85 00 00 00 00 00 00 00 00 00 00 00 8E 00 00 00 01 00 00 08 A0 0F 18 FC 20 03 2C 01 19 05")
        let body = Array(raw[3..<(raw.count - 2)])
        let a = try VendorProtocol.parseAlarms(body, intervalSeconds: 60)
        #expect(a.count == 4)
        #expect(a[0].kind == .temperatureHigh && a[0].setting.threshold == 40 && a[0].triggered && a[0].count == 1)
        #expect(a[0].durationSeconds == 0x85 * 60)
        #expect(a[1].setting.threshold == -10 && !a[1].triggered)
        #expect(a[2].setting.threshold == 80 && !a[2].triggered)
        #expect(a[3].setting.threshold == 30 && a[3].triggered && a[3].durationSeconds == 0x8E * 60)
        #expect(a.allSatisfy { $0.setting.mode == .single })
    }

    @Test func marksEmptyAndFilled() throws {
        let empty = [0xB3, 0x00, 0x00] + [UInt8](repeating: 0xFF, count: 100)
        #expect(try VendorProtocol.parseMarks(empty, calendar: utc).isEmpty)
        // UT330T capture: one mark 2025-03-18 10:11:03, 15.77 °C
        let one: [UInt8] = [0xB3, 0x00, 0x01, 0x19, 0x03, 0x12, 0x0A, 0x0B, 0x03, 0x29, 0x06, 0x00, 0x00] + [UInt8](repeating: 0xFF, count: 90)
        let m = try VendorProtocol.parseMarks(one, calendar: utc)
        #expect(m == [Mark(date: date(2025, 3, 18, 10, 11, 3), temperature: 15.77, humidity: 0)])
    }

    @Test func dataPageFromDevice() throws {
        let url = try #require(Bundle.module.url(forResource: "page_167", withExtension: "bin", subdirectory: "Fixtures"))
        let raw = [UInt8](try Data(contentsOf: url))
        let p = try VendorProtocol.parseDataPage(raw)
        #expect(p.totalPages == 1 && p.pageIndex == 1)
        #expect(p.samples.count == 168) // backup taken while the logger was still recording
        #expect(p.samples[0].t == 28.97 && p.samples[0].h == 53.6)
        // Must agree with the CSV the logger wrote on its own drive (0.1 °C resolution).
        let csv = try CSVImporter.parse(text: CSVImporter.decodeText(Data(contentsOf: Bundle.module.url(forResource: "device_2022", withExtension: "CSV", subdirectory: "Fixtures")!)))
        #expect(csv.readings.count == 138)
        for (i, r) in csv.readings.enumerated() {
            #expect(abs(p.samples[i].t - r.temperature) <= 0.051, "sample \(i)")
            #expect(abs(p.samples[i].h - r.humidity) <= 0.051, "sample \(i)")
        }
    }

    @Test func dataPageRejectsFramedAnswer() {
        #expect(throws: LoggerError.self) { try VendorProtocol.parseDataPage(hexBytes("5A A5 07 B5 1A 05 0E 0B 2E 0F 21")) }
    }

    @Test func serialParameterBlock() throws {
        let full = hexBytes("5A A5 23 01 00 02 00 DE 0D 18 FC 20 03 2C 01 02 00 03 00 01 07 01 00 1A 0C 0B 13 11 32 00 01 00 30 00 00 FF FF FF 37 07")
        let body = Array(full[3..<(full.count - 2)])
        var s = LoggerSettings()
        let (model, time) = try SerialProtocol.parseParameters(body, into: &s, calendar: utc)
        #expect(model == 2)
        #expect(time == date(2026, 12, 11, 19, 17, 50))
        #expect(s[alarm: .temperatureHigh].threshold == 35.5)
        #expect(s[alarm: .temperatureLow].threshold == -10)
        #expect(s[alarm: .humidityHigh].threshold == 80)
        #expect(s[alarm: .humidityLow].threshold == 30)
        #expect(s.intervalSeconds == 10 && s.startDelayMinutes == 3)
        #expect(s.recordingMode == .circulatory && s.deviceID == 7 && s.timeZoneOffsetHours == 1)
        #expect(s.stopWithKey == false && s.startMode == .key && s.scheduledStart == nil)
        // Writing back the unchanged settings must reproduce the block (except flag + clock).
        let w = SerialProtocol.writeParameters(original: Array(body[2...]), settings: s, now: date(2026, 12, 11, 19, 17, 50), calendar: utc)
        var expected = Array(body)
        expected[1] = 0x01
        expected[2 + 17] = 1
        #expect(w == expected)
    }

    @Test func serialAlarmBlock() throws {
        let full = hexBytes("5A A5 10 02 00 02 01 01 01 5A 00 00 00 00 00 00 00 05 F6 6B 02")
        let body = Array(full[3..<(full.count - 2)])
        var s = LoggerSettings()
        try SerialProtocol.parseAlarmParameters(body, into: &s)
        #expect(s[alarm: .temperatureHigh].mode == .accumulate && s[alarm: .temperatureHigh].delaySeconds == 90)
        #expect(s[alarm: .humidityLow].mode == .single)
        #expect(s.temperatureAdjust == 0.5 && s.humidityAdjust == -1.0)
        #expect(SerialProtocol.writeAlarmParameters(original: Array(body[2...]), settings: s) == [0x02, 0x01] + Array(body[2...]))
    }
}
