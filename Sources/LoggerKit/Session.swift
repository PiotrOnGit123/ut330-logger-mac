import Foundation

/// A downloaded (or imported) record with all its context. This is what the History keeps.
public struct LoggerSession: Identifiable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable { case device, imported, demo }

    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var source: Source
    public var snapshot: DeviceSnapshot?
    public var readings: [Reading]
    public var notes: String
    public var importedFrom: String?

    public init(id: UUID = UUID(), name: String, createdAt: Date = Date(), source: Source, snapshot: DeviceSnapshot?,
                readings: [Reading], notes: String = "", importedFrom: String? = nil) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.source = source
        self.snapshot = snapshot
        self.readings = readings
        self.notes = notes
        self.importedFrom = importedFrom
    }

    public var intervalSeconds: Int {
        if let i = snapshot?.report.intervalSeconds, i > 0 { return i }
        if readings.count >= 2 { return max(1, Int(readings[1].date.timeIntervalSince(readings[0].date).rounded())) }
        return 60
    }

    public var settings: LoggerSettings { snapshot?.settings ?? LoggerSettings() }

    /// Alarm results: the logger's own when available, otherwise computed locally.
    public var alarmResults: [AlarmResult] {
        if let a = snapshot?.alarms, !a.isEmpty { return a }
        return AlarmEvaluator.evaluate(readings, settings: settings, intervalSeconds: intervalSeconds)
    }

    public var marks: [Mark] { snapshot?.marks ?? [] }

    public var hasTemperatureOnly: Bool { readings.allSatisfy { $0.humidity == 0 } && !readings.isEmpty }

    public static func defaultName(start: Date?, serial: String?) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm"
        let s = start.map { f.string(from: $0) } ?? f.string(from: Date())
        return "Record \(s)" + ((serial?.isEmpty ?? true) ? "" : " – \(serial!)")
    }
}

/// Metadata stored next to the binary samples.
struct SessionMeta: Codable {
    var version = 1
    var id: UUID
    var name: String
    var createdAt: Date
    var source: LoggerSession.Source
    var snapshot: DeviceSnapshot?
    var notes: String
    var importedFrom: String?
    var count: Int
    var firstDate: Date?
    var lastDate: Date?
}

/// Lightweight entry for the history list (does not load the samples).
public struct SessionSummary: Identifiable, Sendable, Equatable, Hashable {
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var source: LoggerSession.Source
    public var count: Int
    public var firstDate: Date?
    public var lastDate: Date?
    public var serial: String?
    public var alarm: Bool
}

/// Persists sessions in ~/Library/Application Support/THC Logger/History.
public final class SessionStore: @unchecked Sendable {
    public let directory: URL
    private let fm = FileManager.default

    public init(directory: URL? = nil) {
        if let d = directory {
            self.directory = d
        } else {
            let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.directory = base.appendingPathComponent("THC Logger/History", isDirectory: true)
        }
        try? fm.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    private func metaURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }
    private func dataURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).samples") }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    public func save(_ s: LoggerSession) throws {
        let meta = SessionMeta(id: s.id, name: s.name, createdAt: s.createdAt, source: s.source, snapshot: s.snapshot,
                               notes: s.notes, importedFrom: s.importedFrom, count: s.readings.count,
                               firstDate: s.readings.first?.date, lastDate: s.readings.last?.date)
        try Self.encoder.encode(meta).write(to: metaURL(s.id), options: .atomic)
        try Self.encodeSamples(s.readings).write(to: dataURL(s.id), options: .atomic)
    }

    /// Updates only the metadata (rename / notes).
    public func saveMeta(_ s: LoggerSession) throws {
        let meta = SessionMeta(id: s.id, name: s.name, createdAt: s.createdAt, source: s.source, snapshot: s.snapshot,
                               notes: s.notes, importedFrom: s.importedFrom, count: s.readings.count,
                               firstDate: s.readings.first?.date, lastDate: s.readings.last?.date)
        try Self.encoder.encode(meta).write(to: metaURL(s.id), options: .atomic)
    }

    public func list() -> [SessionSummary] {
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let d = try? Data(contentsOf: url), let m = try? Self.decoder.decode(SessionMeta.self, from: d) else { return nil }
            return SessionSummary(id: m.id, name: m.name, createdAt: m.createdAt, source: m.source, count: m.count,
                                  firstDate: m.firstDate, lastDate: m.lastDate, serial: m.snapshot?.info.serialNumber,
                                  alarm: m.snapshot?.alarms.contains(where: { $0.triggered }) ?? false)
        }.sorted { $0.createdAt > $1.createdAt }
    }

    public func load(_ id: UUID) throws -> LoggerSession {
        let m = try Self.decoder.decode(SessionMeta.self, from: Data(contentsOf: metaURL(id)))
        let readings = try Self.decodeSamples(Data(contentsOf: dataURL(id)))
        return LoggerSession(id: m.id, name: m.name, createdAt: m.createdAt, source: m.source, snapshot: m.snapshot,
                             readings: readings, notes: m.notes, importedFrom: m.importedFrom)
    }

    public func delete(_ id: UUID) throws {
        try? fm.removeItem(at: dataURL(id))
        try fm.removeItem(at: metaURL(id))
    }

    public func deleteAll() throws {
        for s in list() { try delete(s.id) }
    }

    // Binary format: "THCS" v1, count (u32), then per sample: time (f64), temperature (f32), humidity (f32).
    static func encodeSamples(_ r: [Reading]) -> Data {
        var d = Data(capacity: 12 + r.count * 16)
        d.append(contentsOf: Array("THCS".utf8))
        var v: UInt32 = 1; d.append(Data(bytes: &v, count: 4))
        var n = UInt32(r.count); d.append(Data(bytes: &n, count: 4))
        for x in r {
            var t = x.date.timeIntervalSince1970.bitPattern.littleEndian
            var a = Float(x.temperature).bitPattern.littleEndian
            var b = Float(x.humidity).bitPattern.littleEndian
            d.append(Data(bytes: &t, count: 8)); d.append(Data(bytes: &a, count: 4)); d.append(Data(bytes: &b, count: 4))
        }
        return d
    }

    static func decodeSamples(_ d: Data) throws -> [Reading] {
        let b = [UInt8](d)
        guard b.count >= 12, String(decoding: b[0..<4], as: UTF8.self) == "THCS" else { throw LoggerError.badResponse("corrupt history file") }
        let n = Int(UInt32(b[8]) | UInt32(b[9]) << 8 | UInt32(b[10]) << 16 | UInt32(b[11]) << 24)
        guard b.count >= 12 + n * 16 else { throw LoggerError.badResponse("truncated history file") }
        var out: [Reading] = []
        out.reserveCapacity(n)
        b.withUnsafeBytes { raw in
            for i in 0..<n {
                let o = 12 + i * 16
                let t = Double(bitPattern: raw.loadUnaligned(fromByteOffset: o, as: UInt64.self).littleEndian)
                let a = Float(bitPattern: raw.loadUnaligned(fromByteOffset: o + 8, as: UInt32.self).littleEndian)
                let h = Float(bitPattern: raw.loadUnaligned(fromByteOffset: o + 12, as: UInt32.self).littleEndian)
                // Round back to the logger's resolution to undo Float conversion noise.
                out.append(Reading(index: i, date: Date(timeIntervalSince1970: t),
                                   temperature: (Double(a) * 100).rounded() / 100, humidity: (Double(h) * 10).rounded() / 10))
            }
        }
        return out
    }
}
