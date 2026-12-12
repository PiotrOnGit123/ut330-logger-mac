import Foundation

/// High level, blocking API of the data logger. Use it from a background queue.
public final class LoggerClient: @unchecked Sendable {
    public let vendor: LoggerTransport
    private let serialFactory: () -> LoggerTransport?
    public var calendar: Calendar
    public var timeout: TimeInterval = 1.5
    public var log: ((String) -> Void)?

    public init(vendor: LoggerTransport, serialFactory: @escaping () -> LoggerTransport? = { nil }, calendar: Calendar = .current) {
        self.vendor = vendor
        self.serialFactory = serialFactory
        self.calendar = calendar
    }

    /// Opens the real USB logger.
    public static func openUSB() throws -> LoggerClient {
        let v = try USBVendorTransport()
        v.drain()
        return LoggerClient(vendor: v, serialFactory: { try? SerialTransport() })
    }

    public func close() { vendor.close() }

    // MARK: Low level helpers

    @discardableResult
    func cmd(_ body: [UInt8]) throws -> [UInt8] {
        var lastError: Error = LoggerError.timeout("")
        for attempt in 0..<3 {
            do {
                let r = try vendor.exchange(body, timeout: timeout)
                log?("→ \(Bytes.hex(body))  ← \(Bytes.hex(r))")
                return r
            } catch let e as LoggerError {
                lastError = e
                if case .notConnected = e { throw e }
                if case .busy = e { throw e }
                log?("retry \(attempt + 1) after \(e)")
                (vendor as? USBVendorTransport)?.drain()
            }
        }
        throw lastError
    }

    func u8(_ c: VendorCommand) throws -> Int {
        let b = try cmd(VendorProtocol.readU8(c))
        guard b.count >= 3 else { throw LoggerError.badResponse("\(c): \(Bytes.hex(b))") }
        return Int(b[2])
    }

    func u16(_ c: VendorCommand) throws -> Int {
        let b = try cmd(VendorProtocol.readU16(c))
        guard b.count >= 4 else { throw LoggerError.badResponse("\(c): \(Bytes.hex(b))") }
        return Bytes.u16(b, 2)
    }

    func i16(_ c: VendorCommand) throws -> Int {
        let b = try cmd(VendorProtocol.readU16(c))
        guard b.count >= 4 else { throw LoggerError.badResponse("\(c): \(Bytes.hex(b))") }
        return Bytes.i16(b, 2)
    }

    // MARK: Reading

    public func serialNumber() throws -> String {
        try VendorProtocol.parseString(cmd(VendorProtocol.serialNumber), expect: 0xA1)
    }

    public func deviceClock() throws -> (date: Date?, tz: Int) {
        let b = try cmd(VendorProtocol.readClock)
        guard b.count >= 9 else { throw LoggerError.badResponse("clock: \(Bytes.hex(b))") }
        return (Bytes.date(b, 2, calendar: calendar), Int(Int8(bitPattern: b[8])))
    }

    public func readReport() throws -> RecordReport {
        try VendorProtocol.parseReport(cmd(VendorProtocol.report), calendar: calendar)
    }

    public func readMarks() throws -> [Mark] {
        try VendorProtocol.parseMarks(cmd(VendorProtocol.marks), calendar: calendar)
    }

    public func readAlarmResults(intervalSeconds: Int) throws -> [AlarmResult] {
        try VendorProtocol.parseAlarms(cmd(VendorProtocol.alarmResults), intervalSeconds: intervalSeconds)
    }

    public func readSettings() throws -> (settings: LoggerSettings, info: DeviceInfo) {
        var s = LoggerSettings()
        s.unit = try u8(.unit) == 1 ? .fahrenheit : .celsius
        s.reportLanguage = try u8(.language) == 1 ? .chinese : .english
        s.deviceID = try u8(.deviceID)
        let clock = try deviceClock()
        s.timeZoneOffsetHours = clock.tz
        for k in AlarmKind.allCases {
            let mode = try u8(VendorCommand.modeCommand(k))
            let limit = k.isTemperature ? Double(try i16(VendorCommand.limitCommand(k))) / 100 : Double(try u16(VendorCommand.limitCommand(k))) / 10
            let delay = try u16(VendorCommand.delayCommand(k))
            s[alarm: k] = AlarmSetting(mode: AlarmMode(deviceByte: UInt8(mode)), threshold: limit, delaySeconds: delay)
        }
        s.temperatureAdjust = Double(Int8(truncatingIfNeeded: try u8(.tempAdjust))) / 10
        s.humidityAdjust = Double(Int8(truncatingIfNeeded: try u8(.humAdjust))) / 10
        s.recordingMode = try u8(.recordingMode) == 1 ? .circulatory : .normal
        s.intervalSeconds = try u16(.interval) * 5
        s.startDelayMinutes = try u8(.startDelay)
        s.startMode = StartMode(deviceByte: UInt8(try u8(.startMode)))
        let book = try cmd(VendorProtocol.readScheduledStart)
        s.scheduledStart = book.count >= 8 ? Bytes.date(book, 2, calendar: calendar) : nil
        s.stopWithKey = try u8(.stopWithKey) != 1
        s.deviceDescription = try VendorProtocol.parseString(cmd(VendorProtocol.readDescription), expect: 0xA2)
        let st = try cmd(VendorProtocol.readSettingTime)
        var info = DeviceInfo(model: "UT330THC", serialNumber: try serialNumber(), deviceTime: clock.date,
                              settingTime: st.count >= 8 ? Bytes.date(st, 2, calendar: calendar) : nil)
        if let dev = USBVendorTransport.attachedDevices().first {
            info.usbSerial = dev.serial
            if dev.product.hasPrefix("UT330") { info.model = dev.product.replacingOccurrences(of: " Device", with: "") }
        }
        return (s, info)
    }

    public func readSnapshot() throws -> DeviceSnapshot {
        let (settings, info) = try readSettings()
        let report = try readReport()
        let interval = report.intervalSeconds > 0 ? report.intervalSeconds : settings.intervalSeconds
        let alarms = try readAlarmResults(intervalSeconds: interval)
        let marks = try readMarks()
        return DeviceSnapshot(info: info, settings: settings, report: report, alarms: alarms, marks: marks)
    }

    /// Reads one data page (1 … 63).
    public func readPage(_ page: Int) throws -> VendorProtocol.DataPage {
        var lastError: Error = LoggerError.timeout("data page")
        for _ in 0..<3 {
            do {
                let raw = try vendor.exchangeRaw(VendorProtocol.dataPage(page), maxLength: VendorProtocol.pageSize, timeout: 3)
                let p = try VendorProtocol.parseDataPage(raw)
                return p
            } catch let e as LoggerError {
                lastError = e
                if case .notConnected = e { throw e }
                (vendor as? USBVendorTransport)?.drain()
            }
        }
        throw lastError
    }

    /// Downloads all samples of the current record.
    /// - Parameter progress: called with 0…1; return false to cancel.
    public func downloadReadings(report: RecordReport, progress: (Double) -> Bool = { _ in true }) throws -> [Reading] {
        guard report.count > 0 else { return [] }
        var samples: [(t: Double, h: Double)] = []
        samples.reserveCapacity(report.count + 16)
        let first = try readPage(1)
        samples += first.samples
        let total = max(first.totalPages, 1)
        if !progress(1.0 / Double(total)) { throw CancellationError() }
        if total > 1 {
            for p in 2...total {
                let page = try readPage(p)
                samples += page.samples
                if !progress(Double(p) / Double(total)) { throw CancellationError() }
            }
        }
        return Self.makeReadings(samples, report: report)
    }

    /// Fetches only the pages from `fromIndex` on (used for live updates).
    public func downloadTail(report: RecordReport, fromIndex: Int) throws -> [Reading] {
        guard report.count > fromIndex else { return [] }
        let startPage = fromIndex / VendorProtocol.samplesPerPage + 1
        let endPage = (report.count - 1) / VendorProtocol.samplesPerPage + 1
        var out: [Reading] = []
        for p in startPage...max(startPage, endPage) {
            let page = try readPage(p)
            let base = (p - 1) * VendorProtocol.samplesPerPage
            for (i, s) in page.samples.enumerated() where base + i >= fromIndex {
                out.append(Self.reading(index: base + i, sample: s, report: report))
            }
        }
        return out
    }

    static func reading(index: Int, sample: (t: Double, h: Double), report: RecordReport) -> Reading {
        let start = report.startTime ?? Date(timeIntervalSince1970: 0)
        return Reading(index: index, date: start.addingTimeInterval(Double(index * report.intervalSeconds)),
                       temperature: sample.t, humidity: sample.h)
    }

    public static func makeReadings(_ samples: [(t: Double, h: Double)], report: RecordReport) -> [Reading] {
        samples.enumerated().map { reading(index: $0.offset, sample: $0.element, report: report) }
    }

    // MARK: Control

    public func stopRecording() throws {
        try cmd(VendorProtocol.stop)
    }

    /// Sets the logger clock (and, when the serial channel is available, the time zone).
    public func syncClock(to date: Date = Date(), timeZoneOffsetHours tz: Int) throws {
        try cmd(VendorProtocol.writeClock(date, tz: tz, calendar: calendar))
        if let serial = serialFactory() {
            defer { serial.close() }
            let block = try serial.exchange(SerialProtocol.readParameters, timeout: timeout)
            guard block.count >= 2 + SerialProtocol.parameterBlockSize else { return }
            var p = Array(block[2..<(2 + SerialProtocol.parameterBlockSize)])
            p[16] = UInt8(bitPattern: Int8(clamping: tz))
            p[17] = 1
            p.replaceSubrange(18..<24, with: Bytes.dateBytes(date, calendar: calendar))
            _ = try serial.exchange([0x01, 0x01] + p, timeout: timeout)
        }
    }

    /// Starts a new record right now (the logger clears the previous record when it starts).
    /// Implemented with the scheduled start that the logger honours while plugged in.
    public func startRecordingNow(leadSeconds: Int = 3) throws {
        let clock = try deviceClock()
        let base = clock.date ?? Date()
        let when = base.addingTimeInterval(Double(max(leadSeconds, 2)))
        try cmd(VendorProtocol.writeScheduledStart(when, calendar: calendar))
        try cmd(VendorProtocol.writeU8(.startMode, StartMode.scheduled.rawValue))
    }

    // MARK: Writing settings

    public struct WriteResult: Sendable {
        public var settings: LoggerSettings
        public var usedSerialChannel: Bool
        public var mismatches: [String]
    }

    /// Writes all parameters, then reads them back to verify.
    /// The official PC protocol (CDC serial) is used when available because it writes everything
    /// atomically, including the time zone and the "setting time"; otherwise every field is written
    /// through the vendor channel.
    public func writeSettings(_ s: LoggerSettings, syncClock: Bool = true, now: Date = Date()) throws -> WriteResult {
        // A scheduled start that is already stored on the logger (e.g. the one that started the current
        // recording) is kept as it is: it may lie in the past and must not be re-armed.
        let basic = s.validationErrors(now: now, allowPastSchedule: true)
        guard basic.isEmpty else { throw LoggerError.invalidSettings(basic) }
        var scheduleUnchanged = false
        if s.startMode == .scheduled, let d = s.scheduledStart {
            let current = try readSettings().settings
            scheduleUnchanged = current.startMode == .scheduled && current.scheduledStart == d
            if d <= now && !scheduleUnchanged {
                throw LoggerError.invalidSettings(s.validationErrors(now: now))
            }
        }
        var usedSerial = false
        if let serial = serialFactory() {
            defer { serial.close() }
            do {
                try writeViaSerial(serial, s, now: now)
                usedSerial = true
            } catch {
                log?("serial write failed: \(error); falling back to vendor channel")
            }
        }
        if !usedSerial {
            try writeViaVendor(s)
            if syncClock { try cmd(VendorProtocol.writeClock(now, tz: s.timeZoneOffsetHours, calendar: calendar)) }
        }
        // Description, language and scheduled start are also written through the vendor channel
        // (idempotent; makes both paths equivalent).
        try cmd(VendorProtocol.writeDescription(s.deviceDescription))
        try cmd(VendorProtocol.writeU8(.language, s.reportLanguage.rawValue))
        if s.startMode == .scheduled, let d = s.scheduledStart, !scheduleUnchanged {
            try cmd(VendorProtocol.writeScheduledStart(d, calendar: calendar))
            try cmd(VendorProtocol.writeU8(.startMode, StartMode.scheduled.rawValue))
        }
        let back = try readSettings().settings
        return WriteResult(settings: back, usedSerialChannel: usedSerial, mismatches: Self.differences(s, back, includeTimeZone: usedSerial))
    }

    func writeViaSerial(_ serial: LoggerTransport, _ s: LoggerSettings, now: Date) throws {
        let params = try serial.exchange(SerialProtocol.readParameters, timeout: timeout)
        guard params.count >= 2 + SerialProtocol.parameterBlockSize else { throw LoggerError.badResponse("parameters") }
        let w = SerialProtocol.writeParameters(original: Array(params[2...]), settings: s, now: now, calendar: calendar)
        let r1 = try serial.exchange(w, timeout: 2)
        guard r1.first == 0x01 else { throw LoggerError.rejected("parameters") }
        let alarms = try serial.exchange(SerialProtocol.readAlarmParameters, timeout: timeout)
        guard alarms.count >= 2 + SerialProtocol.alarmBlockSize else { throw LoggerError.badResponse("alarm parameters") }
        let r2 = try serial.exchange(SerialProtocol.writeAlarmParameters(original: Array(alarms[2...]), settings: s), timeout: 2)
        guard r2.first == 0x02 else { throw LoggerError.rejected("alarm parameters") }
        _ = try serial.exchange(SerialProtocol.writeLanguage(s.reportLanguage), timeout: timeout)
        _ = try serial.exchange(SerialProtocol.writeDescription(s.deviceDescription), timeout: timeout)
    }

    func writeViaVendor(_ s: LoggerSettings) throws {
        try cmd(VendorProtocol.writeU8(.unit, s.unit.rawValue))
        try cmd(VendorProtocol.writeU8(.deviceID, s.deviceID))
        for k in AlarmKind.allCases {
            let a = s[alarm: k]
            try cmd(VendorProtocol.writeU8(VendorCommand.modeCommand(k), a.mode.rawValue))
            let raw = k.isTemperature ? Int((a.threshold * 100).rounded()) : Int((a.threshold * 10).rounded())
            try cmd(VendorProtocol.writeU16(VendorCommand.limitCommand(k), raw))
            try cmd(VendorProtocol.writeU16(VendorCommand.delayCommand(k), a.delaySeconds))
        }
        try cmd(VendorProtocol.writeU8(.tempAdjust, Int((s.temperatureAdjust * 10).rounded())))
        try cmd(VendorProtocol.writeU8(.humAdjust, Int((s.humidityAdjust * 10).rounded())))
        try cmd(VendorProtocol.writeU8(.recordingMode, s.recordingMode.rawValue))
        try cmd(VendorProtocol.writeU16(.interval, s.intervalSeconds / 5))
        try cmd(VendorProtocol.writeU8(.startDelay, s.startDelayMinutes))
        try cmd(VendorProtocol.writeU8(.stopWithKey, s.stopWithKey ? 0 : 1))
        try cmd(VendorProtocol.writeU8(.startMode, s.startMode.rawValue))
    }

    /// Lists fields whose read-back value differs from what was written.
    public static func differences(_ a: LoggerSettings, _ b: LoggerSettings, includeTimeZone: Bool = true) -> [String] {
        var d: [String] = []
        func cmp<T: Equatable>(_ name: String, _ x: T, _ y: T) { if x != y { d.append("\(name): wrote \(x), logger has \(y)") } }
        func near(_ name: String, _ x: Double, _ y: Double, _ eps: Double) { if abs(x - y) > eps { d.append("\(name): wrote \(x), logger has \(y)") } }
        cmp("Unit", a.unit, b.unit)
        cmp("Report language", a.reportLanguage, b.reportLanguage)
        cmp("Device ID", a.deviceID, b.deviceID)
        cmp("Description", String(a.deviceDescription.prefix(LoggerSettings.descriptionMaxLength)), b.deviceDescription)
        if includeTimeZone { cmp("Time zone", a.timeZoneOffsetHours, b.timeZoneOffsetHours) }
        for k in AlarmKind.allCases {
            cmp("\(k.name) mode", a[alarm: k].mode, b[alarm: k].mode)
            near("\(k.name) threshold", a[alarm: k].threshold, b[alarm: k].threshold, k.isTemperature ? 0.006 : 0.06)
            cmp("\(k.name) delay", a[alarm: k].delaySeconds, b[alarm: k].delaySeconds)
        }
        near("Temperature adjusting", a.temperatureAdjust, b.temperatureAdjust, 0.06)
        near("Humidity adjusting", a.humidityAdjust, b.humidityAdjust, 0.06)
        cmp("Recording mode", a.recordingMode, b.recordingMode)
        cmp("Interval", a.intervalSeconds, b.intervalSeconds)
        cmp("Start delay", a.startDelayMinutes, b.startDelayMinutes)
        cmp("Start mode", a.startMode, b.startMode)
        cmp("Stop with key", a.stopWithKey, b.stopWithKey)
        if a.startMode == .scheduled, let x = a.scheduledStart {
            if let y = b.scheduledStart { if abs(x.timeIntervalSince(y)) > 1.5 { d.append("Scheduled start: wrote \(x), logger has \(y)") } }
            else { d.append("Scheduled start not stored") }
        }
        return d
    }
}
