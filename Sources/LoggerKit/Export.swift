import Foundation

public struct ExportOptions: Sendable, Equatable {
    public enum Separator: String, CaseIterable, Sendable, Identifiable {
        case comma = ",", semicolon = ";", tab = "\t"
        public var id: String { rawValue }
        public var name: String {
            switch self { case .comma: return "Comma (,)"; case .semicolon: return "Semicolon (;)"; case .tab: return "Tab" }
        }
    }
    public var unit: TemperatureUnit = .celsius
    public var separator: Separator = .comma
    public var decimalComma = false
    public var dateFormat = "yyyy-MM-dd HH:mm:ss"
    public var includeIndex = true
    public var includeDewPoint = false
    public var includeMarks = true
    public init() {}
}

public enum Exporter {
    static func number(_ v: Double, _ decimals: Int, _ o: ExportOptions) -> String {
        let s = String(format: "%.\(decimals)f", v)
        return o.decimalComma ? s.replacingOccurrences(of: ".", with: ",") : s
    }

    // MARK: CSV

    public static func csv(_ s: LoggerSession, readings: ArraySlice<Reading>? = nil, options o: ExportOptions = ExportOptions()) -> String {
        let rows = readings ?? s.readings[...]
        let df = DateFormatter()
        df.dateFormat = o.dateFormat
        df.locale = Locale(identifier: "en_US_POSIX")
        let sep = o.separator.rawValue
        let markDates = Set(s.marks.map { $0.date.timeIntervalSince1970.rounded() })
        var header: [String] = []
        if o.includeIndex { header.append("No.") }
        header += ["Date Time", "Temperature (\(o.unit.symbol))", "Humidity (%RH)"]
        if o.includeDewPoint { header.append("Dew point (\(o.unit.symbol))") }
        if o.includeMarks, !markDates.isEmpty { header.append("Mark") }
        var out = header.joined(separator: sep) + "\r\n"
        out.reserveCapacity(rows.count * 48)
        for r in rows {
            var f: [String] = []
            if o.includeIndex { f.append(String(r.index + 1)) }
            f.append(df.string(from: r.date))
            f.append(number(o.unit.fromCelsius(r.temperature), 2, o))
            f.append(number(r.humidity, 1, o))
            if o.includeDewPoint {
                let dp = Statistics.dewPoint(temperature: r.temperature, humidity: r.humidity)
                f.append(dp.isFinite ? number(o.unit.fromCelsius(dp), 2, o) : "")
            }
            if o.includeMarks, !markDates.isEmpty { f.append(markDates.contains(r.date.timeIntervalSince1970.rounded()) ? "M" : "") }
            out += f.joined(separator: sep) + "\r\n"
        }
        return out
    }

    // MARK: JSON

    public static func json(_ s: LoggerSession) throws -> Data {
        struct Out: Encodable {
            struct R: Encodable { let index: Int; let time: Date; let temperatureC: Double; let humidity: Double }
            let name: String
            let snapshot: DeviceSnapshot?
            let readings: [R]
        }
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(Out(name: s.name, snapshot: s.snapshot,
                                readings: s.readings.map { .init(index: $0.index, time: $0.date, temperatureC: $0.temperature, humidity: $0.humidity) }))
    }

    // MARK: Excel (.xlsx)

    public static func xlsx(_ s: LoggerSession, readings: ArraySlice<Reading>? = nil, unit: TemperatureUnit = .celsius) throws -> Data {
        let rows = readings ?? s.readings[...]
        let st = Statistics.summarize(rows)
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        df.locale = Locale(identifier: "en_US_POSIX")
        func esc(_ x: String) -> String {
            x.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        func col(_ i: Int) -> String { String(UnicodeScalar(UInt8(65 + i))) }
        func strCell(_ r: Int, _ c: Int, _ v: String, style: Int = 0) -> String {
            "<c r=\"\(col(c))\(r)\" t=\"inlineStr\"\(style > 0 ? " s=\"\(style)\"" : "")><is><t xml:space=\"preserve\">\(esc(v))</t></is></c>"
        }
        func numCell(_ r: Int, _ c: Int, _ v: Double, style: Int = 0) -> String {
            "<c r=\"\(col(c))\(r)\"\(style > 0 ? " s=\"\(style)\"" : "")><v>\(v)</v></c>"
        }
        // Excel serial date (days since 1899-12-30), in local wall-clock time (daylight saving aware).
        let tz = TimeZone.current
        func excelDate(_ d: Date) -> Double { (d.timeIntervalSince1970 + Double(tz.secondsFromGMT(for: d))) / 86400 + 25569 }

        // Sheet 1 – data
        var data = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/></sheetView></sheetViews><cols><col min=\"1\" max=\"1\" width=\"8\" customWidth=\"1\"/><col min=\"2\" max=\"2\" width=\"20\" customWidth=\"1\"/><col min=\"3\" max=\"4\" width=\"16\" customWidth=\"1\"/></cols><sheetData>"
        data += "<row r=\"1\">" + strCell(1, 0, "No.", style: 1) + strCell(1, 1, "Date Time", style: 1) + strCell(1, 2, "Temperature (\(unit.symbol))", style: 1) + strCell(1, 3, "Humidity (%RH)", style: 1) + "</row>"
        var rn = 2
        for r in rows {
            data += "<row r=\"\(rn)\">" + numCell(rn, 0, Double(r.index + 1)) + numCell(rn, 1, excelDate(r.date), style: 2)
                + numCell(rn, 2, (unit.fromCelsius(r.temperature) * 100).rounded() / 100, style: 4) + numCell(rn, 3, r.humidity, style: 3) + "</row>"
            rn += 1
        }
        data += "</sheetData></worksheet>"

        // Sheet 2 – summary
        var lines: [(String, String)] = [("Name", s.name)]
        if let snap = s.snapshot {
            lines += [("Model", snap.info.model), ("Serial number", snap.info.serialNumber),
                      ("Device ID", String(snap.settings.deviceID)), ("Description", snap.settings.deviceDescription),
                      ("Start mode", snap.report.startMode.shortName), ("Status", snap.report.status.name),
                      ("Interval", Formatters.duration(snap.report.intervalSeconds)), ("Recording mode", snap.settings.recordingMode.shortName)]
        }
        lines += [("Start", st.start.map { df.string(from: $0) } ?? "-"), ("End", st.end.map { df.string(from: $0) } ?? "-"),
                  ("Records", String(st.count)),
                  ("Max temperature", String(format: "%.2f %@", unit.fromCelsius(st.maxTemperature), unit.symbol)),
                  ("Min temperature", String(format: "%.2f %@", unit.fromCelsius(st.minTemperature), unit.symbol)),
                  ("Average temperature", String(format: "%.2f %@", unit.fromCelsius(st.avgTemperature), unit.symbol)),
                  ("MKT", String(format: "%.2f %@", unit.fromCelsius(st.mkt), unit.symbol)),
                  ("Max humidity", String(format: "%.1f %%RH", st.maxHumidity)),
                  ("Min humidity", String(format: "%.1f %%RH", st.minHumidity)),
                  ("Average humidity", String(format: "%.1f %%RH", st.avgHumidity))]
        for a in s.alarmResults {
            let th = a.kind.isTemperature ? String(format: "%.1f %@", unit.fromCelsius(a.setting.threshold), unit.symbol) : String(format: "%.1f %%RH", a.setting.threshold)
            lines.append(("Alarm \(a.kind.shortName) \(th)", "\(a.triggered ? "ALARM" : "OK") – \(a.count)× – \(Formatters.duration(a.durationSeconds)) (\(a.setting.mode.name), delay \(Formatters.duration(a.setting.delaySeconds)))"))
        }
        var sum = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><cols><col min=\"1\" max=\"1\" width=\"30\" customWidth=\"1\"/><col min=\"2\" max=\"2\" width=\"60\" customWidth=\"1\"/></cols><sheetData>"
        for (i, l) in lines.enumerated() { sum += "<row r=\"\(i + 1)\">" + strCell(i + 1, 0, l.0, style: 1) + strCell(i + 1, 1, l.1) + "</row>" }
        sum += "</sheetData></worksheet>"

        let styles = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><numFmts count="3"><numFmt numFmtId="164" formatCode="yyyy\\-mm\\-dd\\ hh:mm:ss"/><numFmt numFmtId="165" formatCode="0.0"/><numFmt numFmtId="166" formatCode="0.00"/></numFmts><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="5"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="165" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="166" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/></cellXfs></styleSheet>
        """
        let workbook = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Data" sheetId="1" r:id="rId1"/><sheet name="Summary" sheetId="2" r:id="rId2"/></sheets></workbook>
        """
        let wbRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet2.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/worksheets/sheet2.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>
        """
        var zip = ZipWriter()
        zip.add("[Content_Types].xml", Data(contentTypes.utf8))
        zip.add("_rels/.rels", Data(rootRels.utf8))
        zip.add("xl/workbook.xml", Data(workbook.utf8))
        zip.add("xl/_rels/workbook.xml.rels", Data(wbRels.utf8))
        zip.add("xl/styles.xml", Data(styles.utf8))
        zip.add("xl/worksheets/sheet1.xml", Data(data.utf8))
        zip.add("xl/worksheets/sheet2.xml", Data(sum.utf8))
        return zip.finish()
    }
}

// MARK: - Minimal ZIP writer (stored entries)

public struct ZipWriter {
    private var body = Data()
    private var central = Data()
    private var count: UInt16 = 0

    public init() {}

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        d.withUnsafeBytes { p in for b in p { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) } }
        return c ^ 0xFFFF_FFFF
    }

    private static func le16(_ v: UInt16) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 2) }
    private static func le32(_ v: UInt32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }

    public mutating func add(_ name: String, _ content: Data) {
        let n = Data(name.utf8)
        let crc = Self.crc32(content)
        let offset = UInt32(body.count)
        let size = UInt32(content.count)
        // DOS time 2000-01-01 00:00
        let time: UInt16 = 0, date: UInt16 = (20 << 9) | (1 << 5) | 1
        var local = Data()
        local += Self.le32(0x0403_4B50) + Self.le16(20) + Self.le16(0x0800) + Self.le16(0) + Self.le16(time) + Self.le16(date)
        local += Self.le32(crc) + Self.le32(size) + Self.le32(size) + Self.le16(UInt16(n.count)) + Self.le16(0) + n
        body += local + content
        var c = Data()
        c += Self.le32(0x0201_4B50) + Self.le16(20) + Self.le16(20) + Self.le16(0x0800) + Self.le16(0) + Self.le16(time) + Self.le16(date)
        c += Self.le32(crc) + Self.le32(size) + Self.le32(size) + Self.le16(UInt16(n.count)) + Self.le16(0) + Self.le16(0)
        c += Self.le16(0) + Self.le16(0) + Self.le32(0) + Self.le32(offset) + n
        central += c
        count += 1
    }

    public mutating func finish() -> Data {
        var end = Data()
        end += Self.le32(0x0605_4B50) + Self.le16(0) + Self.le16(0) + Self.le16(count) + Self.le16(count)
        end += Self.le32(UInt32(central.count)) + Self.le32(UInt32(body.count)) + Self.le16(0)
        return body + central + end
    }
}

// MARK: - Formatting shared by exports and UI

public enum Formatters {
    public static func duration(_ seconds: Int) -> String {
        if seconds <= 0 { return "0 s" }
        let d = seconds / 86400, h = seconds % 86400 / 3600, m = seconds % 3600 / 60, s = seconds % 60
        var parts: [String] = []
        if d > 0 { parts.append("\(d) d") }
        if h > 0 { parts.append("\(h) h") }
        if m > 0 { parts.append("\(m) min") }
        if s > 0 { parts.append("\(s) s") }
        return parts.joined(separator: " ")
    }

    public static func duration(_ t: TimeInterval) -> String { duration(Int(t.rounded())) }
}
