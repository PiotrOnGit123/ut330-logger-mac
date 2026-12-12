import Foundation

/// A software model of the UT330THC that speaks both USB protocols.
/// Used by the unit tests and by the app's "Demo logger" mode.
public final class VirtualLogger: @unchecked Sendable {
    public var settings = LoggerSettings()
    public var serialNumber = "C000DEMO01"
    public var modelCode: UInt8 = 2
    /// Offset between the logger's clock and the host clock.
    public var clockOffset: TimeInterval = 0
    public var settingTime: Date?
    public var now: () -> Date = { Date() }
    public var calendar = Calendar.current
    public var capacity = LoggerSettings.capacity
    public private(set) var status: RecordStatus = .idle
    public private(set) var recordStart: Date?
    public private(set) var recordStop: Date?
    public private(set) var recordInterval = 60
    public private(set) var recordStartMode: StartMode = .key
    public var marks: [Mark] = []
    /// Value generator: seconds since record start → (°C, %RH)
    public var signal: (TimeInterval) -> (Double, Double) = { t in
        let day = t / 86_400 * 2 * .pi
        return (21 + 3 * sin(day) + 0.6 * sin(t / 900), 48 - 9 * sin(day + 0.7) + 2 * sin(t / 1300))
    }
    private var pendingSchedule: Date?
    private let lock = NSRecursiveLock()
    public var commandLog: [[UInt8]] = []

    public init() {
        settings.timeZoneOffsetHours = TimeZone.current.secondsFromGMT() / 3600
    }

    public var deviceNow: Date { now().addingTimeInterval(clockOffset) }

    // MARK: Simulation

    private func update() {
        let t = deviceNow
        if status != .recording, let p = pendingSchedule, t >= p {
            beginRecord(at: p, mode: .scheduled)
        }
        if status == .recording, settings.recordingMode == .normal, rawCount(at: t) >= capacity {
            status = .memoryFull
            recordStop = recordStart?.addingTimeInterval(Double((capacity - 1) * recordInterval))
        }
    }

    private func beginRecord(at date: Date, mode: StartMode) {
        status = .recording
        recordStart = date
        recordStop = nil
        recordInterval = settings.intervalSeconds
        recordStartMode = mode
        pendingSchedule = nil
        marks = []
    }

    private func rawCount(at t: Date) -> Int {
        guard let s = recordStart, t >= s else { return 0 }
        let end = (status == .recording ? t : (recordStop ?? t))
        return Int(end.timeIntervalSince(s)) / recordInterval + 1
    }

    /// Number of samples currently stored.
    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        update()
        return min(rawCount(at: deviceNow), capacity)
    }

    /// Index of the oldest stored sample (non-zero only in circulatory mode after wrap-around).
    private var firstStoredIndex: Int { max(0, rawCount(at: deviceNow) - capacity) }

    public func sample(_ i: Int) -> (Double, Double) {
        let (t, h) = signal(Double(i * recordInterval))
        let tt = ((t + settings.temperatureAdjust) * 100).rounded() / 100
        let hh = (min(99.9, max(0, h + settings.humidityAdjust)) * 10).rounded() / 10
        return (tt, hh)
    }

    public func storedReadings() -> [Reading] {
        let n = count
        let first = firstStoredIndex
        let start = (recordStart ?? Date()).addingTimeInterval(Double(first * recordInterval))
        return (0..<n).map { i in
            let s = sample(first + i)
            return Reading(index: i, date: start.addingTimeInterval(Double(i * recordInterval)), temperature: s.0, humidity: s.1)
        }
    }

    // MARK: Test hooks (simulate the physical buttons / unplugging)

    public func pressStartKey() {
        lock.lock(); defer { lock.unlock() }
        if status != .recording { beginRecord(at: deviceNow.addingTimeInterval(Double(settings.startDelayMinutes * 60)), mode: .key) }
    }

    public func pressStopKey() {
        lock.lock(); defer { lock.unlock() }
        guard status == .recording, settings.stopWithKey else { return }
        recordStop = deviceNow
        status = .stoppedByKey
    }

    public func unplug() {
        lock.lock(); defer { lock.unlock() }
        if settings.startMode == .software, status != .recording { beginRecord(at: deviceNow, mode: .software) }
    }

    public func addMark() {
        lock.lock(); defer { lock.unlock() }
        guard status == .recording, marks.count < 10, let s = recordStart else { return }
        let i = max(0, rawCount(at: deviceNow) - 1)
        let v = sample(i)
        marks.append(Mark(date: s.addingTimeInterval(Double(i * recordInterval)), temperature: v.0, humidity: v.1))
    }

    // MARK: Encoding helpers

    private func i16le(_ v: Double, _ scale: Double) -> [UInt8] { Bytes.le16(Int((v * scale).rounded())) }
    private func dateOrFF(_ d: Date?) -> [UInt8] { d.map { Bytes.dateBytes($0, calendar: calendar) } ?? [0x30, 0, 0, 0xFF, 0xFF, 0xFF] }

    func reportPayload() -> [UInt8] {
        update()
        let readings = storedReadings()
        let st = Statistics.summarize(readings)
        var p: [UInt8] = []
        let n = readings.count
        p += [UInt8(n & 0xFF), UInt8((n >> 8) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 24) & 0xFF)]
        p += Bytes.le16(n)
        p += dateOrFF(readings.first?.date ?? recordStart)
        p += dateOrFF(recordStop ?? readings.last?.date)
        p += i16le(st.maxTemperature, 100) + i16le(st.minTemperature, 100) + i16le(st.avgTemperature, 100)
        p += i16le(st.maxHumidity, 10) + i16le(st.minHumidity, 10) + i16le(st.avgHumidity, 10)
        p += i16le(st.mkt, 100)
        p += [UInt8(recordStartMode.rawValue), UInt8(status.code)]
        p += Bytes.le16(recordInterval / 5)
        p += [UInt8(settings.startDelayMinutes), 0, 0]
        return p
    }

    func alarmPayload() -> [UInt8] {
        let results = AlarmEvaluator.evaluate(storedReadings(), settings: settings, intervalSeconds: recordInterval)
        var p: [UInt8] = []
        for k in AlarmKind.allCases { p.append(UInt8(settings[alarm: k].mode.rawValue)) }
        for k in AlarmKind.allCases { p += Bytes.le16(settings[alarm: k].delaySeconds) }
        for r in results { p += Bytes.le16(r.count) }
        for r in results {
            let s = r.durationSeconds / max(recordInterval, 1)
            p += [UInt8(s & 0xFF), UInt8((s >> 8) & 0xFF), UInt8((s >> 16) & 0xFF), UInt8((s >> 24) & 0xFF)]
        }
        for (i, r) in results.enumerated() { p.append(r.triggered ? UInt8(1 << i) : 0) }
        p += i16le(settings[alarm: .temperatureHigh].threshold, 100) + i16le(settings[alarm: .temperatureLow].threshold, 100)
        p += i16le(settings[alarm: .humidityHigh].threshold, 10) + i16le(settings[alarm: .humidityLow].threshold, 10)
        return p
    }

    func marksPayload() -> [UInt8] {
        var p: [UInt8] = [UInt8(marks.count)]
        for m in marks.prefix(10) {
            p += Bytes.dateBytes(m.date, calendar: calendar) + i16le(m.temperature, 100) + i16le(m.humidity, 10)
        }
        p += [UInt8](repeating: 0xFF, count: (10 - min(marks.count, 10)) * 10)
        return p
    }

    func page(_ index: Int) -> [UInt8] {
        let readings = storedReadings()
        let per = VendorProtocol.samplesPerPage
        let total = max(1, (readings.count + per - 1) / per)
        let lo = min(readings.count, (max(index, 1) - 1) * per)
        let hi = min(readings.count, lo + per)
        var p: [UInt8] = [UInt8(total), UInt8(index)] + Bytes.le16((hi - lo) * 4)
        for r in readings[lo..<hi] { p += i16le(r.temperature, 100) + i16le(r.humidity, 10) }
        p += [UInt8](repeating: 0xFF, count: VendorProtocol.pageSize - p.count)
        return p
    }

    // MARK: Command handling

    func handleVendor(_ b: [UInt8]) -> [UInt8]? {
        lock.lock(); defer { lock.unlock() }
        update()
        commandLog.append(b)
        guard let c = b.first else { return nil }
        let rw = b.count > 1 ? b[1] : 0
        let w = rw == 1
        func v8(_ x: Int) -> [UInt8] { [c, rw, UInt8(truncatingIfNeeded: x)] }
        func v16(_ x: Int) -> [UInt8] { [c, rw] + Bytes.le16(x) }
        func arg16() -> Int { b.count >= 4 ? Bytes.u16(b, 2) : 0 }
        func argS16() -> Int { b.count >= 4 ? Bytes.i16(b, 2) : 0 }
        func arg8() -> Int { b.count >= 3 ? Int(b[2]) : 0 }
        switch c {
        case 0x04: return [0x04, 0x00, 0xDF, 0x01]
        case 0xA1: return [0xA1, 0x00, UInt8(serialNumber.utf8.count)] + Array(serialNumber.utf8)
        case 0xA2:
            if w, b.count >= 3 {
                let n = min(Int(b[2]), b.count - 3)
                settings.deviceDescription = String(decoding: b[3..<(3 + n)], as: UTF8.self)
            }
            return [0xA2, rw, UInt8(settings.deviceDescription.utf8.count)] + Array(settings.deviceDescription.utf8)
        case 0xB2: return [0xB2, 0x00] + reportPayload()
        case 0xB3: return [0xB3, 0x00] + marksPayload()
        case 0xB4: return [0xB4, 0x00] + alarmPayload()
        case 0xE0: if w { settings.unit = arg8() == 1 ? .fahrenheit : .celsius }; return v8(settings.unit.rawValue)
        case 0xE1: if w { settings.reportLanguage = arg8() == 1 ? .chinese : .english }; return v8(settings.reportLanguage.rawValue)
        case 0xE2: if w { settings.deviceID = arg8() }; return v8(settings.deviceID)
        case 0xE3:
            if w, b.count >= 8, let d = Bytes.date(b, 2, calendar: calendar) { clockOffset = d.timeIntervalSince(now()) }
            return [0xE3, rw] + Bytes.dateBytes(deviceNow, calendar: calendar) + [UInt8(bitPattern: Int8(clamping: settings.timeZoneOffsetHours))]
        case 0xE4, 0xE7, 0xEA, 0xED:
            let k = AlarmKind(rawValue: Int(c - 0xE4) / 3)!
            if w { settings[alarm: k].mode = AlarmMode(deviceByte: UInt8(arg8())) }
            return v8(settings[alarm: k].mode.rawValue)
        case 0xE5, 0xE8, 0xEB, 0xEE:
            let k = AlarmKind(rawValue: Int(c - 0xE5) / 3)!
            if w { settings[alarm: k].threshold = k.isTemperature ? Double(argS16()) / 100 : Double(arg16()) / 10 }
            return v16(Int((settings[alarm: k].threshold * (k.isTemperature ? 100 : 10)).rounded()))
        case 0xE6, 0xE9, 0xEC, 0xEF:
            let k = AlarmKind(rawValue: Int(c - 0xE6) / 3)!
            if w { settings[alarm: k].delaySeconds = arg16() }
            return v16(settings[alarm: k].delaySeconds)
        case 0xF0: if w { settings.temperatureAdjust = Double(Int8(bitPattern: UInt8(arg8()))) / 10 }; return v8(Int((settings.temperatureAdjust * 10).rounded()))
        case 0xF1: if w { settings.humidityAdjust = Double(Int8(bitPattern: UInt8(arg8()))) / 10 }; return v8(Int((settings.humidityAdjust * 10).rounded()))
        case 0xF2: if w { settings.recordingMode = arg8() == 1 ? .circulatory : .normal }; return v8(settings.recordingMode.rawValue)
        case 0xF3: if w { settings.intervalSeconds = arg16() * 5 }; return v16(settings.intervalSeconds / 5)
        case 0xF4: if w { settings.startDelayMinutes = arg8() }; return v8(settings.startDelayMinutes)
        case 0xF5:
            if w {
                settings.startMode = StartMode(deviceByte: UInt8(arg8()))
                if settings.startMode == .scheduled, let s = settings.scheduledStart { pendingSchedule = s } else { pendingSchedule = nil }
                update()
            }
            return v8(settings.startMode.rawValue)
        case 0xF6:
            if w, b.count >= 8 { settings.scheduledStart = Bytes.date(b, 2, calendar: calendar) }
            if settings.startMode == .scheduled { pendingSchedule = settings.scheduledStart }
            return [0xF6, rw] + dateOrFF(settings.scheduledStart)
        case 0xF7:
            if w, status == .recording { recordStop = deviceNow; status = .stoppedBySoftware; pendingSchedule = nil }
            return [0xF7, 0x01, 0x00]
        case 0xF8: if w { settings.stopWithKey = arg8() != 1 }; return v8(settings.stopWithKey ? 0 : 1)
        case 0xF9: return [0xF9, 0x00] + dateOrFF(settingTime)
        default: return nil
        }
    }

    func parameterBlock() -> [UInt8] {
        var p = [UInt8](repeating: 0, count: SerialProtocol.parameterBlockSize)
        p[0] = modelCode
        p = Array(SerialProtocol.writeParameters(original: p, settings: settings, now: deviceNow, calendar: calendar).dropFirst(2))
        p[13] = status == .recording ? 1 : 0
        p[17] = 0
        if settings.startMode != .scheduled || settings.scheduledStart == nil { p.replaceSubrange(27..<33, with: [0x30, 0, 0, 0xFF, 0xFF, 0xFF]) }
        return p
    }

    func handleSerial(_ b: [UInt8]) -> [UInt8]? {
        lock.lock(); defer { lock.unlock() }
        update()
        commandLog.append(b)
        guard let c = b.first else { return nil }
        switch (c, b.count > 1 ? b[1] : 0) {
        case (0x01, 0x00): return [0x01, 0x00] + parameterBlock()
        case (0x01, 0x01):
            guard b.count >= 2 + SerialProtocol.parameterBlockSize else { return nil }
            var s = settings
            if let (_, devTime) = try? SerialProtocol.parseParameters(b, into: &s, calendar: calendar) {
                if let d = devTime { clockOffset = d.timeIntervalSince(now()) }
                settings = s
                settingTime = deviceNow
                if s.startMode == .scheduled { pendingSchedule = s.scheduledStart } else { pendingSchedule = nil }
            }
            return [0x01, 0x01] + Array(b[2...])
        case (0x02, 0x00):
            var p = [UInt8](repeating: 0, count: SerialProtocol.alarmBlockSize)
            p = Array(SerialProtocol.writeAlarmParameters(original: p, settings: settings).dropFirst(2))
            return [0x02, 0x00] + p
        case (0x02, 0x01):
            try? SerialProtocol.parseAlarmParameters(b, into: &settings)
            return b
        case (0x03, let rw):
            if rw == 1, b.count >= 3 { settings.reportLanguage = b[2] == 1 ? .chinese : .english }
            return [0x03, rw, UInt8(settings.reportLanguage.rawValue), 0xDF] + [UInt8](repeating: 0, count: 12)
        case (0xA1, _): return [0xA1, 0x00, UInt8(serialNumber.utf8.count)] + Array(serialNumber.utf8)
        case (0xA2, let rw):
            if rw == 1, b.count >= 3 {
                let n = min(Int(b[2]), b.count - 3)
                settings.deviceDescription = String(decoding: b[3..<(3 + n)], as: UTF8.self)
            }
            return [0xA2, rw, UInt8(settings.deviceDescription.utf8.count)] + Array(settings.deviceDescription.utf8)
        case (0xB5, _): return [0xB5] + dateOrFF(settingTime)
        default: return nil
        }
    }

    // MARK: Transports

    public func vendorTransport() -> LoggerTransport { VirtualTransport(logger: self, serial: false) }
    public func serialTransport() -> LoggerTransport { VirtualTransport(logger: self, serial: true) }

    public func makeClient(withSerial: Bool = true) -> LoggerClient {
        let c = LoggerClient(vendor: vendorTransport(), serialFactory: withSerial ? { [unowned self] in self.serialTransport() } : { nil }, calendar: calendar)
        return c
    }
}

final class VirtualTransport: LoggerTransport {
    let logger: VirtualLogger
    let serial: Bool
    init(logger: VirtualLogger, serial: Bool) { self.logger = logger; self.serial = serial }

    func exchange(_ body: [UInt8], timeout: TimeInterval) throws -> [UInt8] {
        let r = serial ? logger.handleSerial(body) : logger.handleVendor(body)
        guard let resp = r else { throw LoggerError.timeout("virtual \(Bytes.hex(body))") }
        // Round-trip through the real framing code.
        guard let (b, _) = try Frame.decode(Frame.encode(resp)) else { throw LoggerError.badResponse("frame") }
        return b
    }

    func exchangeRaw(_ body: [UInt8], maxLength: Int, timeout: TimeInterval) throws -> [UInt8] {
        if !serial, body.first == 0xB5 {
            logger.lock_free_log(body)
            return logger.page(body.count >= 3 ? Int(body[2]) : 1)
        }
        let r = serial ? logger.handleSerial(body) : logger.handleVendor(body)
        guard let resp = r else { throw LoggerError.timeout("virtual") }
        return Frame.encode(resp)
    }

    func close() {}
}

extension VirtualLogger {
    func lock_free_log(_ b: [UInt8]) { commandLog.append(b) }
}
