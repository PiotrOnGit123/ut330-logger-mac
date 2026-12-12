import AppKit
import Foundation
import LoggerKit
import SwiftUI
import UniformTypeIdentifiers
@preconcurrency import UserNotifications

enum SidebarItem: Hashable {
    case device
    case session(UUID)
    case driveFile(URL)
}

struct BusyState: Equatable {
    var message: String
    var progress: Double?
    var cancellable = false
    /// Token cancelled by the banner's Cancel button (nil: the device download's own token).
    var cancel: CancelToken?
    static func == (a: BusyState, b: BusyState) -> Bool {
        a.message == b.message && a.progress == b.progress && a.cancellable == b.cancellable && a.cancel === b.cancel
    }
}

/// Cancellation flag shared with the device queue.
final class CancelToken: @unchecked Sendable {
    var cancelled = false
}

struct AlertItem: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

@Observable
@MainActor
final class AppModel {
    let prefs = Preferences()
    let store = SessionStore()

    // Device
    var devicePresent = false
    var demoMode = false
    var snapshot: DeviceSnapshot?
    var deviceError: String?
    var lastRefresh: Date?
    var deviceSession: LoggerSession?
    var liveActive = false

    // History & navigation
    var sessions: [SessionSummary] = []
    var selection: SidebarItem? = .device
    var openSession: LoggerSession?
    var driveFiles: [LoggerDrive.File] = []

    // UI state
    var busy: BusyState?
    var alert: AlertItem?
    var showParameters = false
    /// Visible chart window of the record on screen (used by "export visible range").
    var chartWindow: ClosedRange<Date>?
    var communicationLog: [String] = []

    private let queue = DispatchQueue(label: "thclogger.device", qos: .userInitiated)
    private var monitor: DeviceMonitor?
    private var liveTask: Task<Void, Never>?
    private var demo: VirtualLogger?
    private let cancelToken = CancelToken()
    private var lastSavedCount = 0
    private var lastSavedAt = Date.distantPast
    private var notesSaveTask: Task<Void, Never>?
    private var notifiedAlarms: Set<AlarmKind> = []

    init() {
        reloadHistory()
        refreshDriveFiles()
        if CommandLine.arguments.contains("--demo") { enableDemo(true) }
    }

    func start() {
        guard monitor == nil else { return }
        monitor = DeviceMonitor { [weak self] present in
            Task { @MainActor in self?.devicePresenceChanged(present) }
        }
        monitor?.start()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshDriveFiles() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshDriveFiles() }
        }
    }

    // MARK: - Device access

    private func clientFactory() -> () throws -> LoggerClient {
        if demoMode, let d = demo { return { d.makeClient() } }
        return { try LoggerClient.openUSB() }
    }

    /// Runs blocking device work on the device queue.
    func device<T>(_ work: @escaping (LoggerClient) throws -> T) async throws -> T {
        let factory = clientFactory()
        let logSink: (String) -> Void = { [weak self] line in
            Task { @MainActor in
                guard let self else { return }
                self.communicationLog.append("\(Fmt.time.string(from: Date()))  \(line)")
                if self.communicationLog.count > 2000 { self.communicationLog.removeFirst(500) }
            }
        }
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                do {
                    let c = try factory()
                    c.log = logSink
                    defer { c.close() }
                    cont.resume(returning: try work(c))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func devicePresenceChanged(_ present: Bool) {
        if demoMode { return }
        let was = devicePresent
        devicePresent = present
        if present && !was {
            Task { await connected() }
        } else if !present && was {
            stopLive()
            snapshot = nil
            deviceError = nil
            refreshDriveFiles()
        }
    }

    private func connected() async {
        deviceError = nil
        // Right after plugging in, the USB interfaces may need a moment before they answer.
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1.5)) }
            guard devicePresent else { return }
            if await refresh(quiet: attempt < 2) { break }
        }
        guard let snap = snapshot else { return }
        if prefs.autoSyncClock, let dt = snap.info.deviceTime, abs(dt.timeIntervalSinceNow) > 2 {
            await syncClock(silent: true)
        }
        if prefs.autoDownload, snap.report.count > 0 {
            await download()
        }
        startLiveIfNeeded()
        refreshDriveFiles()
    }

    @discardableResult
    func refresh(quiet: Bool = false) async -> Bool {
        do {
            let s = try await device { try $0.readSnapshot() }
            snapshot = s
            lastRefresh = Date()
            deviceError = nil
            return true
        } catch {
            if !quiet { handle(error, context: "Reading the logger") }
            return false
        }
    }

    func handle(_ error: Error, context: String) {
        if error is CancellationError { return }
        let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        deviceError = msg
        if case LoggerError.notConnected = error { return }
        alert = AlertItem(title: context + " failed", message: msg)
    }

    // MARK: - Download

    func download() async {
        guard busy == nil else { return }
        cancelToken.cancelled = false
        busy = BusyState(message: "Downloading data…", progress: 0, cancellable: true)
        defer { busy = nil }
        do {
            let token = cancelToken
            let (snap, readings) = try await device { [weak self] c -> (DeviceSnapshot, [Reading]) in
                let s = try c.readSnapshot()
                let r = try c.downloadReadings(report: s.report) { p in
                    Task { @MainActor in self?.busy?.progress = p }
                    return !token.cancelled
                }
                return (s, r)
            }
            snapshot = snap
            lastRefresh = Date()
            let session = makeDeviceSession(snap, readings)
            deviceSession = session
            lastSavedCount = readings.count
            lastSavedAt = Date()
            notifiedAlarms = []
            if !readings.isEmpty { saveToHistory(session) }
        } catch {
            handle(error, context: "Download")
        }
    }

    func cancelBusy() { (busy?.cancel ?? cancelToken).cancelled = true }

    private func makeDeviceSession(_ snap: DeviceSnapshot, _ readings: [Reading]) -> LoggerSession {
        // Re-use the history entry of the same record (same logger + same start time).
        let key = historyKey(snap)
        let existing = sessions.first { s in
            guard s.source != .imported, let f = s.firstDate else { return false }
            return s.serial == snap.info.serialNumber && abs(f.timeIntervalSince(key ?? .distantPast)) < 1
        }
        let name = existing?.name ?? LoggerSession.defaultName(start: snap.report.startTime, serial: snap.info.serialNumber)
        return LoggerSession(id: existing?.id ?? UUID(), name: name, createdAt: existing?.createdAt ?? Date(),
                             source: demoMode ? .demo : .device, snapshot: snap, readings: readings)
    }

    private func historyKey(_ s: DeviceSnapshot) -> Date? { s.report.startTime }

    private func saveToHistory(_ s: LoggerSession) {
        // Demo records are never stored in the user's History.
        if demoMode || s.source == .demo { return }
        do {
            try store.save(s)
            reloadHistory()
        } catch {
            alert = AlertItem(title: "Could not save to History", message: error.localizedDescription)
        }
    }

    // MARK: - Live updates

    func startLiveIfNeeded() {
        guard prefs.liveUpdates, liveTask == nil, devicePresent else { return }
        liveActive = true
        liveTask = Task { [weak self] in
            while !Task.isCancelled {
                let secs = await MainActor.run { self?.prefs.livePollSeconds ?? 5 }
                try? await Task.sleep(for: .seconds(secs))
                guard let self, !Task.isCancelled else { return }
                await self.liveTick()
            }
        }
    }

    func stopLive() {
        liveTask?.cancel()
        liveTask = nil
        liveActive = false
    }

    func setLive(_ on: Bool) {
        prefs.liveUpdates = on
        if on { startLiveIfNeeded() } else { stopLive() }
    }

    private func liveTick() async {
        guard devicePresent, busy == nil else { return }
        let haveCount = deviceSession?.readings.count ?? 0
        let currentStart = deviceSession?.snapshot?.report.startTime
        do {
            let (report, marks, tail) = try await device { c -> (RecordReport, [Mark], [Reading]) in
                let r = try c.readReport()
                let m = try c.readMarks()
                var t: [Reading] = []
                if let cs = currentStart, let rs = r.startTime, abs(cs.timeIntervalSince(rs)) < 1, r.count > haveCount {
                    t = try c.downloadTail(report: r, fromIndex: haveCount)
                }
                return (r, m, t)
            }
            deviceError = nil
            lastRefresh = Date()
            let newRecord: Bool = {
                guard let a = snapshot?.report.startTime, let b = report.startTime else { return snapshot?.report.startTime != report.startTime }
                return abs(a.timeIntervalSince(b)) >= 1
            }()
            let statusChanged = snapshot?.report.status != report.status
            snapshot?.report = report
            snapshot?.marks = marks
            if newRecord || (deviceSession == nil && report.count > 0) {
                await refresh()
                if prefs.autoDownload || deviceSession != nil { await download() }
                return
            }
            if statusChanged {
                await refresh()
                if let snap = snapshot, var s = deviceSession {
                    s.snapshot = snap
                    deviceSession = s
                    saveToHistory(s)
                }
            }
            if var s = deviceSession, !tail.isEmpty {
                s.readings += tail
                s.snapshot?.report = report
                s.snapshot?.marks = marks
                deviceSession = s
                checkLiveAlarms(tail, settings: s.settings)
                if s.readings.count - lastSavedCount >= 30 || Date().timeIntervalSince(lastSavedAt) > 60 {
                    saveToHistory(s)
                    lastSavedCount = s.readings.count
                    lastSavedAt = Date()
                }
            }
        } catch {
            if case LoggerError.notConnected = error { return }
            deviceError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func checkLiveAlarms(_ new: [Reading], settings: LoggerSettings) {
        guard prefs.alarmNotifications, let last = new.last else { return }
        for k in AlarmKind.allCases {
            let a = settings[alarm: k]
            if AlarmEvaluator.isOutside(k, last, threshold: a.threshold) {
                if !notifiedAlarms.contains(k) {
                    notifiedAlarms.insert(k)
                    let value = k.isTemperature ? Fmt.temp(last.temperature, prefs.displayUnit) : Fmt.hum(last.humidity)
                    let limit = k.isTemperature ? Fmt.temp(a.threshold, prefs.displayUnit) : Fmt.hum(a.threshold)
                    notify(title: "\(k.name) alarm", body: "\(value) (limit \(limit)) at \(Fmt.time.string(from: last.date))")
                }
            } else {
                notifiedAlarms.remove(k)
            }
        }
    }

    private func notify(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = body
            c.sound = .default
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }

    // MARK: - Control

    func stopRecording() async {
        do {
            try await device { try $0.stopRecording() }
            await refresh()
            if let s = snapshot, deviceSession != nil {
                deviceSession?.snapshot = s
                if let ds = deviceSession { saveToHistory(ds) }
            }
        } catch { handle(error, context: "Stop recording") }
    }

    func startNewRecording() async {
        guard busy == nil else { return }
        busy = BusyState(message: "Starting a new recording…", progress: nil)
        do {
            try await device { try $0.startRecordingNow(leadSeconds: 3) }
            try await Task.sleep(for: .seconds(4.5))
            busy = nil
            deviceSession = nil
            await refresh()
            if let s = snapshot { deviceSession = makeDeviceSession(s, []) }
            await download()
            startLiveIfNeeded()
        } catch {
            busy = nil
            handle(error, context: "Start recording")
        }
    }

    func syncClock(silent: Bool = false) async {
        do {
            let tz = TimeZone.current.secondsFromGMT() / 3600
            try await device { try $0.syncClock(to: Date(), timeZoneOffsetHours: tz) }
            await refresh()
            if !silent { alert = AlertItem(title: "Clock synchronised", message: "The logger clock now matches this Mac (UTC\(tz >= 0 ? "+" : "")\(tz)).") }
        } catch { handle(error, context: "Clock synchronisation") }
    }

    func writeSettings(_ s: LoggerSettings) async -> Bool {
        busy = BusyState(message: "Writing parameters…", progress: nil)
        defer { busy = nil }
        do {
            let r = try await device { try $0.writeSettings(s, syncClock: true, now: Date()) }
            await refresh()
            if !r.mismatches.isEmpty {
                alert = AlertItem(title: "Some parameters were not accepted", message: r.mismatches.joined(separator: "\n"))
                return false
            }
            return true
        } catch {
            handle(error, context: "Writing parameters")
            return false
        }
    }

    // MARK: - Demo

    func enableDemo(_ on: Bool) {
        stopLive()
        demoMode = on
        snapshot = nil
        deviceSession = nil
        if on {
            let v = VirtualLogger()
            v.serialNumber = "DEMO000001"
            v.settings.intervalSeconds = 60
            v.settings.deviceDescription = "Demo logger"
            v.settings[alarm: .temperatureHigh].threshold = 25
            v.clockOffset = 0
            let realNow = Date()
            // `--demo-full`: a logger with a full memory (64 000 readings) – for performance checks.
            let full = CommandLine.arguments.contains("--demo-full")
            v.now = { realNow.addingTimeInterval(full ? -Double(LoggerSettings.capacity - 1) * 60 - 30 : -3 * 86_400) }
            v.pressStartKey()
            v.now = { realNow.addingTimeInterval(-2 * 86_400) }
            v.addMark()
            v.now = { realNow.addingTimeInterval(-86_400 + 3600 * 5) }
            v.addMark()
            v.now = { Date() }
            demo = v
            devicePresent = true
            selection = .device
            Task { await connected() }
        } else {
            demo = nil
            devicePresent = USBVendorTransport.isDevicePresent()
            if devicePresent { Task { await connected() } }
        }
    }

    // MARK: - History

    func reloadHistory() { sessions = store.list() }

    func loadSession(_ id: UUID) {
        if openSession?.id == id { return }
        do { openSession = try store.load(id) } catch {
            openSession = nil
            alert = AlertItem(title: "Cannot open record", message: error.localizedDescription)
        }
    }

    /// The in-memory copy of a record, or the stored one.
    private func sessionForEdit(_ id: UUID) -> LoggerSession? {
        if let s = deviceSession, s.id == id { return s }
        if let s = openSession, s.id == id { return s }
        return try? store.load(id)
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var s = sessionForEdit(id) else { return }
        s.name = trimmed
        if openSession?.id == id { openSession?.name = trimmed }
        if deviceSession?.id == id { deviceSession?.name = trimmed }
        do { try store.saveMeta(s) } catch {
            alert = AlertItem(title: "Could not rename the record", message: error.localizedDescription)
        }
        reloadHistory()
    }

    /// Notes are applied and written to disk shortly after typing stops (keeps typing smooth).
    func updateNotes(_ id: UUID, _ notes: String) {
        notesSaveTask?.cancel()
        notesSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            if self.openSession?.id == id { self.openSession?.notes = notes }
            if self.deviceSession?.id == id { self.deviceSession?.notes = notes }
            guard var s = self.sessionForEdit(id) else { return }
            s.notes = notes
            if s.source == .demo { return }
            try? self.store.saveMeta(s)
        }
    }

    func delete(_ ids: [UUID]) {
        for id in ids {
            try? store.delete(id)
            if openSession?.id == id { openSession = nil }
            if case .session(id) = selection { selection = .device }
        }
        reloadHistory()
    }

    func deleteAllHistory() {
        try? store.deleteAll()
        openSession = nil
        if case .session = selection { selection = .device }
        reloadHistory()
    }

    func importCSV() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.commaSeparatedText, .plainText, UTType(filenameExtension: "csv") ?? .commaSeparatedText]
        p.allowsMultipleSelection = true
        p.message = "Choose CSV files written by the logger (DATA LOGGER drive) or exported by this app"
        if let v = LoggerDrive.volumes().first { p.directoryURL = v }
        guard p.runModal() == .OK else { return }
        importFiles(p.urls)
    }

    func importFiles(_ urls: [URL]) {
        var last: UUID?
        for u in urls {
            do {
                let s = try CSVImporter.load(url: u)
                // Importing the same file again opens the existing entry instead of adding a duplicate.
                if let dup = sessions.first(where: { $0.source == .imported && $0.count == s.readings.count && $0.firstDate == s.readings.first?.date && $0.lastDate == s.readings.last?.date }) {
                    last = dup.id
                    continue
                }
                try store.save(s)
                last = s.id
            } catch {
                alert = AlertItem(title: "Import of \(u.lastPathComponent) failed", message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
        reloadHistory()
        if let id = last { selection = .session(id) }
    }

    /// Lists the logger's USB drive in the background: the first access may wait for the user's
    /// "removable volume" permission, which must never freeze the app.
    func refreshDriveFiles() {
        Task.detached(priority: .utility) {
            let files = LoggerDrive.files()
            await MainActor.run { self.driveFiles = files }
        }
    }

    // MARK: - Current session helpers

    var currentSession: LoggerSession? {
        switch selection {
        case .device: return deviceSession
        case .session(let id): return openSession?.id == id ? openSession : nil
        default: return nil
        }
    }
}
