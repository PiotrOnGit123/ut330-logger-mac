import Foundation

/// Errors raised while talking to the logger.
public enum LoggerError: Error, LocalizedError, Equatable {
    case notConnected
    case busy(String)
    case timeout(String)
    case io(String)
    case badResponse(String)
    case rejected(String)
    case invalidSettings([String])

    public var errorDescription: String? {
        switch self {
        case .notConnected: return "The data logger is not connected."
        case .busy(let s): return "The data logger is in use by another program. \(s)"
        case .timeout(let s): return "The data logger did not answer (\(s))."
        case .io(let s): return "USB communication error: \(s)"
        case .badResponse(let s): return "Unexpected answer from the data logger: \(s)"
        case .rejected(let s): return "The data logger rejected the command: \(s)"
        case .invalidSettings(let l): return l.joined(separator: "\n")
        }
    }
}

// MARK: - Byte helpers

public enum Bytes {
    @inlinable public static func u16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
    @inlinable public static func i16(_ b: [UInt8], _ i: Int) -> Int { Int(Int16(bitPattern: UInt16(b[i]) | UInt16(b[i + 1]) << 8)) }
    @inlinable public static func u32(_ b: [UInt8], _ i: Int) -> Int {
        Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24
    }
    @inlinable public static func le16(_ v: Int) -> [UInt8] {
        let u = UInt16(truncatingIfNeeded: v)
        return [UInt8(u & 0xFF), UInt8(u >> 8)]
    }
    public static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }

    /// Decodes the logger's "YY MM DD hh mm ss" wall-clock date (local time).
    public static func date(_ b: [UInt8], _ i: Int, seconds: Bool = true, calendar: Calendar = .current) -> Date? {
        guard b.count >= i + (seconds ? 6 : 5) else { return nil }
        let y = Int(b[i]), mo = Int(b[i + 1]), d = Int(b[i + 2]), h = Int(b[i + 3]), mi = Int(b[i + 4])
        let s = seconds ? Int(b[i + 5]) : 0
        guard (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, s < 60, y < 100 else { return nil }
        var c = DateComponents()
        c.year = 2000 + y; c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = s
        return calendar.date(from: c)
    }

    public static func dateBytes(_ date: Date, seconds: Bool = true, calendar: Calendar = .current) -> [UInt8] {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        var out: [UInt8] = [UInt8(clamping: (c.year ?? 2000) - 2000), UInt8(clamping: c.month ?? 1), UInt8(clamping: c.day ?? 1),
                            UInt8(clamping: c.hour ?? 0), UInt8(clamping: c.minute ?? 0)]
        if seconds { out.append(UInt8(clamping: c.second ?? 0)) }
        return out
    }
}

// MARK: - Framing

/// Frame format (both USB channels): 5A A5 <len> <body…> <checksum lo> <checksum hi>
/// checksum = len + Σbody + 0xFF (little endian). The logger does not verify it,
/// but we always send the correct value.
public enum Frame {
    public static let header: [UInt8] = [0x5A, 0xA5]

    public static func encode(_ body: [UInt8]) -> [UInt8] {
        let sum = body.count + body.reduce(0) { $0 + Int($1) } + 0xFF
        return header + [UInt8(body.count)] + body + [UInt8(sum & 0xFF), UInt8((sum >> 8) & 0xFF)]
    }

    /// Extracts the body (command bytes + payload) of the first complete frame in `bytes`.
    /// Returns nil when the buffer does not yet contain a complete frame.
    public static func decode(_ bytes: [UInt8]) throws -> (body: [UInt8], consumed: Int)? {
        guard let start = firstHeader(in: bytes) else {
            if bytes.count > 1 { throw LoggerError.badResponse("no frame header in \(Bytes.hex(Array(bytes.prefix(16))))") }
            return nil
        }
        guard bytes.count >= start + 3 else { return nil }
        let len = Int(bytes[start + 2])
        guard bytes.count >= start + 3 + len else { return nil }
        let body = Array(bytes[(start + 3)..<(start + 3 + len)])
        let consumed = min(bytes.count, start + 3 + len + 2)
        return (body, consumed)
    }

    static func firstHeader(in b: [UInt8]) -> Int? {
        guard b.count >= 2 else { return nil }
        for i in 0..<(b.count - 1) where b[i] == 0x5A && b[i + 1] == 0xA5 { return i }
        return nil
    }
}

// MARK: - Vendor channel commands (USB interface #3, used by the official Android app)

/// Command bytes of the vendor ("phone") protocol. Each command is `[cmd, rw, value…]`
/// with rw = 0 for read and 1 for write. The answer echoes `cmd rw` followed by the value.
public enum VendorCommand: UInt8, CaseIterable, Sendable {
    case checkConnect = 0x04
    case serialNumber = 0xA1
    case deviceDescription = 0xA2
    case report = 0xB2
    case marks = 0xB3
    case alarmResults = 0xB4
    case dataPage = 0xB5
    case unit = 0xE0
    case language = 0xE1
    case deviceID = 0xE2
    case clock = 0xE3
    case tempHighMode = 0xE4, tempHighLimit = 0xE5, tempHighDelay = 0xE6
    case tempLowMode = 0xE7, tempLowLimit = 0xE8, tempLowDelay = 0xE9
    case humHighMode = 0xEA, humHighLimit = 0xEB, humHighDelay = 0xEC
    case humLowMode = 0xED, humLowLimit = 0xEE, humLowDelay = 0xEF
    case tempAdjust = 0xF0
    case humAdjust = 0xF1
    case recordingMode = 0xF2
    case interval = 0xF3
    case startDelay = 0xF4
    case startMode = 0xF5
    case scheduledStart = 0xF6
    case stop = 0xF7
    case stopWithKey = 0xF8
    case settingTime = 0xF9

    static func modeCommand(_ k: AlarmKind) -> VendorCommand { [.tempHighMode, .tempLowMode, .humHighMode, .humLowMode][k.rawValue] }
    static func limitCommand(_ k: AlarmKind) -> VendorCommand { [.tempHighLimit, .tempLowLimit, .humHighLimit, .humLowLimit][k.rawValue] }
    static func delayCommand(_ k: AlarmKind) -> VendorCommand { [.tempHighDelay, .tempLowDelay, .humHighDelay, .humLowDelay][k.rawValue] }
}

public enum VendorProtocol {
    /// Number of 4-byte samples per data page.
    public static let samplesPerPage = 1024
    public static let pageHeaderSize = 4
    public static let pageSize = pageHeaderSize + samplesPerPage * 4

    public static func readU8(_ c: VendorCommand) -> [UInt8] { [c.rawValue, 0, 0] }
    public static func writeU8(_ c: VendorCommand, _ v: Int) -> [UInt8] { [c.rawValue, 1, UInt8(truncatingIfNeeded: v)] }
    public static func readU16(_ c: VendorCommand) -> [UInt8] { [c.rawValue, 0, 0, 0] }
    public static func writeU16(_ c: VendorCommand, _ v: Int) -> [UInt8] { [c.rawValue, 1] + Bytes.le16(v) }

    public static let checkConnect: [UInt8] = [0x04, 0x00, 0xDF, 0x00]
    public static let serialNumber: [UInt8] = [0xA1, 0, 0]
    public static let readDescription: [UInt8] = [0xA2, 0]
    public static func writeDescription(_ s: String) -> [UInt8] {
        let bytes = Array(s.utf8.prefix(LoggerSettings.descriptionMaxLength))
        return [0xA2, 1, UInt8(bytes.count)] + bytes
    }
    public static let report: [UInt8] = [0xB2, 0, 0xB3, 1]
    public static let marks: [UInt8] = [0xB3, 0, 0]
    public static let alarmResults: [UInt8] = [0xB4, 0, 0]
    public static func dataPage(_ page: Int) -> [UInt8] { [0xB5, 0, UInt8(truncatingIfNeeded: page)] }
    public static let readClock: [UInt8] = [0xE3, 0, 0, 0, 0, 0, 0, 0, 0]
    public static func writeClock(_ d: Date, tz: Int, calendar: Calendar = .current) -> [UInt8] {
        [0xE3, 1] + Bytes.dateBytes(d, calendar: calendar) + [UInt8(bitPattern: Int8(clamping: tz))]
    }
    public static let readScheduledStart: [UInt8] = [0xF6, 0, 0, 0, 0, 0, 0, 0]
    public static func writeScheduledStart(_ d: Date, calendar: Calendar = .current) -> [UInt8] {
        [0xF6, 1] + Bytes.dateBytes(d, calendar: calendar)
    }
    public static let readSettingTime: [UInt8] = [0xF9, 0, 0, 0, 0, 0, 0, 0]
    public static let stop: [UInt8] = [0xF7, 1, 1]

    // MARK: Parsers (input = full frame body, i.e. starting with the command byte)

    /// Value bytes of an answer (body without `cmd rw`).
    static func value(_ body: [UInt8], expect c: UInt8, minCount: Int) throws -> [UInt8] {
        guard body.count >= 2 + minCount, body[0] == c else {
            throw LoggerError.badResponse("command \(String(format: "%02X", c)): \(Bytes.hex(body))")
        }
        return Array(body[2...])
    }

    public static func parseString(_ body: [UInt8], expect c: UInt8) throws -> String {
        let v = try value(body, expect: c, minCount: 1)
        let n = min(Int(v[0]), v.count - 1)
        let raw = Array(v[1..<(1 + n)])
        return String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .controlCharacters)
    }

    /// B2 report. Offsets relative to the body (cmd = index 0, rw = 1).
    public static func parseReport(_ body: [UInt8], calendar: Calendar = .current) throws -> RecordReport {
        let v = try value(body, expect: 0xB2, minCount: 37)
        // v[0..3] count (u32), v[4..5] count (u16), v[6..11] start, v[12..17] stop,
        // v[18..31] statistics, v[32] start mode, v[33] status, v[34..35] interval/5, v[36] delay
        var r = RecordReport()
        r.count = Bytes.u32(v, 0)
        r.startTime = Bytes.date(v, 6, calendar: calendar)
        r.stopTime = Bytes.date(v, 12, calendar: calendar)
        r.maxTemperature = Double(Bytes.i16(v, 18)) / 100
        r.minTemperature = Double(Bytes.i16(v, 20)) / 100
        r.avgTemperature = Double(Bytes.i16(v, 22)) / 100
        r.maxHumidity = Double(Bytes.u16(v, 24)) / 10
        r.minHumidity = Double(Bytes.u16(v, 26)) / 10
        r.avgHumidity = Double(Bytes.u16(v, 28)) / 10
        r.mkt = Double(Bytes.i16(v, 30)) / 100
        r.startMode = StartMode(deviceByte: v[32])
        r.status = RecordStatus(code: v[33])
        r.intervalSeconds = Bytes.u16(v, 34) * 5
        r.startDelayMinutes = Int(v[36])
        if r.count == 0 {
            r.maxTemperature = 0; r.minTemperature = 0; r.avgTemperature = 0
            r.maxHumidity = 0; r.minHumidity = 0; r.avgHumidity = 0; r.mkt = 0
        }
        return r
    }

    /// B4 alarm configuration + results.
    public static func parseAlarms(_ body: [UInt8], intervalSeconds: Int) throws -> [AlarmResult] {
        let v = try value(body, expect: 0xB4, minCount: 48)
        return AlarmKind.allCases.map { k in
            let i = k.rawValue
            let thresholdRaw = k.isTemperature ? Double(Bytes.i16(v, 40 + i * 2)) / 100 : Double(Bytes.u16(v, 40 + i * 2)) / 10
            let setting = AlarmSetting(mode: AlarmMode(deviceByte: v[i]), threshold: thresholdRaw, delaySeconds: Bytes.u16(v, 4 + i * 2))
            let samples = Bytes.u32(v, 20 + i * 4)
            return AlarmResult(kind: k, setting: setting, count: Bytes.u16(v, 12 + i * 2),
                               durationSeconds: samples * intervalSeconds, triggered: v[36 + i] != 0)
        }
    }

    /// B3 marks (max 10). Each mark: YY MM DD hh mm ss T(i16/100) H(u16/10).
    public static func parseMarks(_ body: [UInt8], calendar: Calendar = .current) throws -> [Mark] {
        let v = try value(body, expect: 0xB3, minCount: 1)
        let n = min(Int(v[0]), 10)
        var out: [Mark] = []
        for i in 0..<n {
            let o = 1 + i * 10
            guard v.count >= o + 10, let d = Bytes.date(v, o, calendar: calendar) else { continue }
            out.append(Mark(date: d, temperature: Double(Bytes.i16(v, o + 6)) / 100, humidity: Double(Bytes.u16(v, o + 8)) / 10))
        }
        return out
    }

    /// A data page is *not* framed: [totalPages, pageIndex, byteCount lo, hi, samples…].
    public struct DataPage: Equatable {
        public var totalPages: Int
        public var pageIndex: Int
        public var samples: [(t: Double, h: Double)]
        public static func == (a: DataPage, b: DataPage) -> Bool {
            a.totalPages == b.totalPages && a.pageIndex == b.pageIndex && a.samples.count == b.samples.count &&
                zip(a.samples, b.samples).allSatisfy { $0.t == $1.t && $0.h == $1.h }
        }
    }

    public static func parseDataPage(_ raw: [UInt8]) throws -> DataPage {
        guard raw.count >= pageHeaderSize else { throw LoggerError.badResponse("data page too short (\(raw.count) bytes)") }
        if raw[0] == 0x5A && raw[1] == 0xA5 { throw LoggerError.badResponse("framed answer instead of data page: \(Bytes.hex(Array(raw.prefix(12))))") }
        let byteCount = Bytes.u16(raw, 2)
        let n = min(byteCount / 4, (raw.count - pageHeaderSize) / 4)
        var samples: [(t: Double, h: Double)] = []
        samples.reserveCapacity(n)
        for i in 0..<n {
            let o = pageHeaderSize + i * 4
            samples.append((Double(Bytes.i16(raw, o)) / 100, Double(Bytes.u16(raw, o + 2)) / 10))
        }
        return DataPage(totalPages: Int(raw[0]), pageIndex: Int(raw[1]), samples: samples)
    }
}

// MARK: - Serial (CDC) channel – protocol used by the official Windows software

public enum SerialProtocol {
    public static let readParameters: [UInt8] = [0x01, 0x00]
    public static let readAlarmParameters: [UInt8] = [0x02, 0x00]
    public static let parameterBlockSize = 33
    public static let alarmBlockSize = 14

    /// Parses the 33 byte parameter block (answer of 01 00).
    public static func parseParameters(_ body: [UInt8], into s: inout LoggerSettings, calendar: Calendar = .current) throws -> (model: Int, deviceTime: Date?) {
        guard body.count >= 2 + parameterBlockSize, body[0] == 0x01 else { throw LoggerError.badResponse("parameters: \(Bytes.hex(body))") }
        let p = Array(body[2...])
        s.unit = p[1] == 1 ? .fahrenheit : .celsius
        s[alarm: .temperatureHigh].threshold = Double(Bytes.i16(p, 2)) / 100
        s[alarm: .temperatureLow].threshold = Double(Bytes.i16(p, 4)) / 100
        s[alarm: .humidityHigh].threshold = Double(Bytes.u16(p, 6)) / 10
        s[alarm: .humidityLow].threshold = Double(Bytes.u16(p, 8)) / 10
        s.intervalSeconds = Bytes.u16(p, 10) * 5
        s.startDelayMinutes = Int(p[12])
        s.recordingMode = p[14] == 1 ? .circulatory : .normal
        s.deviceID = Int(p[15])
        s.timeZoneOffsetHours = Int(Int8(bitPattern: p[16]))
        s.stopWithKey = p[25] != 1
        s.startMode = StartMode(deviceByte: p[26])
        s.scheduledStart = Bytes.date(p, 27, calendar: calendar)
        return (Int(p[0]), Bytes.date(p, 18, calendar: calendar))
    }

    /// Builds the 01 01 write command from the block previously read (keeps unknown bytes).
    public static func writeParameters(original: [UInt8], settings s: LoggerSettings, now: Date, calendar: Calendar = .current) -> [UInt8] {
        var p = original.count >= parameterBlockSize ? Array(original.prefix(parameterBlockSize)) : [UInt8](repeating: 0, count: parameterBlockSize)
        p[1] = UInt8(s.unit.rawValue)
        p.replaceSubrange(2..<4, with: Bytes.le16(Int((s[alarm: .temperatureHigh].threshold * 100).rounded())))
        p.replaceSubrange(4..<6, with: Bytes.le16(Int((s[alarm: .temperatureLow].threshold * 100).rounded())))
        p.replaceSubrange(6..<8, with: Bytes.le16(Int((s[alarm: .humidityHigh].threshold * 10).rounded())))
        p.replaceSubrange(8..<10, with: Bytes.le16(Int((s[alarm: .humidityLow].threshold * 10).rounded())))
        p.replaceSubrange(10..<12, with: Bytes.le16(s.intervalSeconds / 5))
        p[12] = UInt8(clamping: s.startDelayMinutes)
        p[14] = UInt8(s.recordingMode.rawValue)
        p[15] = UInt8(clamping: s.deviceID)
        p[16] = UInt8(bitPattern: Int8(clamping: s.timeZoneOffsetHours))
        p[17] = 1 // "update clock" flag required by the firmware when writing
        p.replaceSubrange(18..<24, with: Bytes.dateBytes(now, calendar: calendar))
        p[25] = s.stopWithKey ? 0 : 1
        p[26] = UInt8(s.startMode.rawValue)
        if s.startMode == .scheduled, let d = s.scheduledStart {
            p.replaceSubrange(27..<33, with: Bytes.dateBytes(d, calendar: calendar))
        }
        return [0x01, 0x01] + p
    }

    /// Parses the 14 byte alarm block (answer of 02 00).
    public static func parseAlarmParameters(_ body: [UInt8], into s: inout LoggerSettings) throws {
        guard body.count >= 2 + alarmBlockSize, body[0] == 0x02 else { throw LoggerError.badResponse("alarm parameters: \(Bytes.hex(body))") }
        let p = Array(body[2...])
        for k in AlarmKind.allCases {
            s[alarm: k].mode = AlarmMode(deviceByte: p[k.rawValue])
            s[alarm: k].delaySeconds = Bytes.u16(p, 4 + k.rawValue * 2)
        }
        s.temperatureAdjust = Double(Int8(bitPattern: p[12])) / 10
        s.humidityAdjust = Double(Int8(bitPattern: p[13])) / 10
    }

    public static func writeAlarmParameters(original: [UInt8], settings s: LoggerSettings) -> [UInt8] {
        var p = original.count >= alarmBlockSize ? Array(original.prefix(alarmBlockSize)) : [UInt8](repeating: 0, count: alarmBlockSize)
        for k in AlarmKind.allCases {
            p[k.rawValue] = UInt8(s[alarm: k].mode.rawValue)
            p.replaceSubrange((4 + k.rawValue * 2)..<(6 + k.rawValue * 2), with: Bytes.le16(s[alarm: k].delaySeconds))
        }
        p[12] = UInt8(bitPattern: Int8(clamping: Int((s.temperatureAdjust * 10).rounded())))
        p[13] = UInt8(bitPattern: Int8(clamping: Int((s.humidityAdjust * 10).rounded())))
        return [0x02, 0x01] + p
    }

    public static func writeLanguage(_ l: ReportLanguage) -> [UInt8] {
        [0x03, 0x01, UInt8(l.rawValue), 0xDF] + [UInt8](repeating: 0, count: 12)
    }

    public static func writeDescription(_ s: String) -> [UInt8] {
        let b = Array(s.utf8.prefix(LoggerSettings.descriptionMaxLength))
        return [0xA2, 0x01, UInt8(b.count)] + b
    }
}
