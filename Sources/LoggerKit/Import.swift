import Foundation

/// Reads the CSV files the logger writes onto its "DATA LOGGER" drive, and CSV files exported by this app.
public enum CSVImporter {
    public static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))

    public static func decodeText(_ d: Data) -> String {
        if let s = String(data: d, encoding: .utf8) { return s }
        if let s = String(data: d, encoding: gb18030) { return s }
        return String(decoding: d, as: UTF8.self)
    }

    public static func load(url: URL) throws -> LoggerSession {
        let d = try Data(contentsOf: url)
        var s = try parse(text: decodeText(d))
        s.name = url.deletingPathExtension().lastPathComponent
        s.importedFrom = url.path
        return s
    }

    public static func parse(text: String) throws -> LoggerSession {
        let lines = text.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let header = lines.first else { throw LoggerError.badResponse("empty file") }
        let sep: Character = header.contains("\t") ? "\t" : (header.filter { $0 == ";" }.count > header.filter { $0 == "," }.count ? ";" : ",")
        let cols = header.split(separator: sep, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let fahrenheit = header.contains("℉") || header.contains("°F") || header.contains("°f")
        let decimalComma = sep == ";" && lines.dropFirst().prefix(5).contains { $0.range(of: #"\d,\d"#, options: .regularExpression) != nil }
        func idx(_ keys: [String]) -> Int? { cols.firstIndex { c in keys.contains { c.contains($0) } } }
        let dateCol = idx(["date", "time", "yy/mm"]) ?? 0
        let tempCol = idx(["temp"]) ?? 1
        let humCol = idx(["hum", "%rh"])
        let formats = ["yyyy/MM/dd  HH:mm:ss", "yyyy/MM/dd HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "dd.MM.yyyy HH:mm:ss", "yyyy/M/d H:mm:ss", "yyyy-MM-dd HH:mm"]
        let fmts: [DateFormatter] = formats.map {
            let f = DateFormatter(); f.dateFormat = $0; f.locale = Locale(identifier: "en_US_POSIX"); return f
        }
        var chosen: DateFormatter?
        func parseDate(_ s: String) -> Date? {
            let t = s.trimmingCharacters(in: .whitespaces)
            if let c = chosen, let d = c.date(from: t) { return d }
            for f in fmts { if let d = f.date(from: t) { chosen = f; return d } }
            let collapsed = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            for f in fmts { if let d = f.date(from: collapsed) { return d } }
            return nil
        }
        func num(_ s: String) -> Double? {
            var t = s.trimmingCharacters(in: .whitespaces)
            if decimalComma { t = t.replacingOccurrences(of: ",", with: ".") }
            return Double(t)
        }
        var readings: [Reading] = []
        for line in lines.dropFirst() {
            let f = line.split(separator: sep, omittingEmptySubsequences: false).map(String.init)
            guard f.count > max(dateCol, tempCol), let d = parseDate(f[dateCol]), let t = num(f[tempCol]) else { continue }
            let h = humCol.flatMap { $0 < f.count ? num(f[$0]) : nil } ?? 0
            readings.append(Reading(index: readings.count, date: d, temperature: fahrenheit ? ((t - 32) / 1.8 * 100).rounded() / 100 : t, humidity: h))
        }
        guard !readings.isEmpty else { throw LoggerError.badResponse("no readings recognised in the file") }
        var report = RecordReport()
        report.count = readings.count
        report.startTime = readings.first?.date
        report.stopTime = readings.last?.date
        if readings.count > 1 { report.intervalSeconds = max(1, Int(readings[1].date.timeIntervalSince(readings[0].date).rounded())) }
        let st = Statistics.summarize(readings)
        report.maxTemperature = st.maxTemperature; report.minTemperature = st.minTemperature; report.avgTemperature = st.avgTemperature
        report.maxHumidity = st.maxHumidity; report.minHumidity = st.minHumidity; report.avgHumidity = st.avgHumidity
        report.mkt = st.mkt
        report.status = .stoppedBySoftware
        var settings = LoggerSettings()
        settings.intervalSeconds = report.intervalSeconds
        settings.unit = fahrenheit ? .fahrenheit : .celsius
        let snap = DeviceSnapshot(info: DeviceInfo(model: "Imported CSV", serialNumber: ""), settings: settings, report: report, alarms: [], marks: [])
        return LoggerSession(name: "Imported", source: .imported, snapshot: snap, readings: readings)
    }
}

/// Finds the logger's USB drive and the reports it generated.
public enum LoggerDrive {
    public static func volumes() -> [URL] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsRemovableKey]
        let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return vols.filter { url in
            let name = (try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? url.lastPathComponent
            return name.uppercased() == "DATA LOGGER"
        }
    }

    public struct File: Identifiable, Hashable, Sendable {
        public var url: URL
        public var size: Int
        public var modified: Date?
        public var id: URL { url }
        public var isPDF: Bool { url.pathExtension.lowercased() == "pdf" }
    }

    public static func files() -> [File] {
        volumes().flatMap { v -> [File] in
            let items = (try? FileManager.default.contentsOfDirectory(at: v, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
            return items.filter { ["csv", "pdf"].contains($0.pathExtension.lowercased()) }.map { u in
                let rv = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return File(url: u, size: rv?.fileSize ?? 0, modified: rv?.contentModificationDate)
            }
        }.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
    }
}
