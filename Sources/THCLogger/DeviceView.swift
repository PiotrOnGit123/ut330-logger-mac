import LoggerKit
import SwiftUI

struct DeviceView: View {
    @Environment(AppModel.self) private var app
    @State private var confirmStop = false
    @State private var confirmStart = false

    var body: some View {
        Group {
            if !app.devicePresent {
                NotConnectedView()
            } else if let snap = app.snapshot {
                VStack(spacing: 0) {
                    DeviceHeader(snap: snap, confirmStop: $confirmStop, confirmStart: $confirmStart)
                    Divider()
                    if let s = app.deviceSession {
                        SessionDetailView(session: s, isLive: app.liveActive)
                    } else if snap.report.count == 0 {
                        ContentUnavailableView {
                            Label("No readings on the logger", systemImage: "tray")
                        } description: {
                            Text(snap.report.status.isRecording ? "The logger is recording – the first reading will appear after one interval." : "Start a recording from here, with the ▶ key, or configure a start mode in Parameters.")
                        } actions: {
                            Button("Start recording now") { confirmStart = true }
                            Button("Parameters…") { app.showParameters = true }
                        }
                    } else {
                        ContentUnavailableView {
                            Label("\(snap.report.count) readings on the logger", systemImage: "arrow.down.circle")
                        } description: {
                            Text("Download them to view the chart, tables and to export.")
                        } actions: {
                            Button("Download data") { Task { await app.download() } }.keyboardShortcut("d")
                        }
                    }
                }
            } else {
                VStack(spacing: 12) {
                    if let e = app.deviceError {
                        ContentUnavailableView {
                            Label("Cannot talk to the logger", systemImage: "exclamationmark.triangle")
                        } description: { Text(e) } actions: {
                            Button("Try again") { Task { await app.refresh() } }
                        }
                    } else {
                        ProgressView("Reading the logger…")
                    }
                }
            }
        }
        .navigationTitle(app.demoMode ? "Demo logger" : (app.snapshot?.info.model ?? "Data logger"))
        .navigationSubtitle(app.snapshot.map { "S/N \($0.info.serialNumber)" } ?? "")
        .toolbar {
            ToolbarItemGroup {
                UnitPicker()
                if let s = app.deviceSession { ExportMenu(session: s) }
            }
        }
        .confirmationDialog("Stop recording?", isPresented: $confirmStop) {
            Button("Stop recording", role: .destructive) { Task { await app.stopRecording() } }
        } message: { Text("The logger stops logging. The readings stay on the logger until a new recording is started.") }
        .confirmationDialog("Start a new recording now?", isPresented: $confirmStart) {
            Button("Start new recording") { Task { await app.startNewRecording() } }
        } message: {
            Text("The logger erases the current record when a new one starts.\(app.deviceSession != nil ? " The downloaded copy stays in History." : (app.snapshot?.report.count ?? 0) > 0 ? " Download the data first if you need it!" : "") Interval: \(Formatters.duration(app.snapshot?.settings.intervalSeconds ?? 60)).")
        }
    }
}

struct DeviceHeader: View {
    let snap: DeviceSnapshot
    @Binding var confirmStop: Bool
    @Binding var confirmStart: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        let r = snap.report
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    StatusPill(status: r.status)
                    if app.liveActive && r.status.isRecording {
                        Label("Live", systemImage: "dot.radiowaves.left.and.right").font(.caption).foregroundStyle(.green)
                            .help("UNI-T UT330 THC Logger fetches new readings every \(app.prefs.livePollSeconds) s while the logger is connected.")
                    }
                    if let e = app.deviceError { Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).lineLimit(1) }
                }
                Text("\(r.count) readings • started \(Fmt.date(r.startTime)) (\(r.startMode.shortName))")
                    .font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    MemoryGauge(count: r.count, mode: snap.settings.recordingMode)
                    ClockView(deviceTime: snap.info.deviceTime, readAt: snap.readAt, tz: snap.settings.timeZoneOffsetHours)
                }
            }
            Spacer()
            HStack(spacing: 8) {
                Button { Task { await app.download() } } label: { Label("Download", systemImage: "arrow.down.circle") }
                    .keyboardShortcut("d")
                    .help("Download all readings from the logger (⌘D)")
                Button { confirmStop = true } label: { Label("Stop", systemImage: "stop.circle") }
                    .disabled(!r.status.isRecording)
                    .help("Stop the current recording")
                Button { confirmStart = true } label: { Label("New recording", systemImage: "record.circle") }
                    .help("Start a new recording immediately (no need to unplug or press a key)")
                Button { app.showParameters = true } label: { Label("Parameters", systemImage: "slider.horizontal.3") }
                    .keyboardShortcut(",", modifiers: [.command, .shift])
                    .help("Read and write the logger parameters (⇧⌘,)")
                Button { Task { await app.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Re-read the logger")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(app.busy != nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct StatusPill: View {
    let status: RecordStatus
    var body: some View {
        Text(status.name)
            .font(.caption.bold())
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(status.isRecording ? Color.green.opacity(0.2) : Color.secondary.opacity(0.15)))
            .foregroundStyle(status.isRecording ? .green : .secondary)
    }
}

struct MemoryGauge: View {
    let count: Int
    let mode: RecordingMode
    var body: some View {
        let f = Double(count) / Double(LoggerSettings.capacity)
        HStack(spacing: 6) {
            Gauge(value: min(f, 1)) { EmptyView() }
                .gaugeStyle(.accessoryLinearCapacity)
                .tint(f > 0.9 ? .orange : .accentColor)
                .frame(width: 90)
            Text(String(format: "%.1f %% memory", f * 100)).font(.caption).foregroundStyle(.secondary)
            if mode == .circulatory { Image(systemName: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.secondary).help("Circulatory mode – oldest readings are overwritten") }
        }
    }
}

struct ClockView: View {
    let deviceTime: Date?
    let readAt: Date
    let tz: Int
    @Environment(AppModel.self) private var app
    var body: some View {
        let drift = deviceTime.map { $0.timeIntervalSince(readAt) } ?? 0
        HStack(spacing: 6) {
            Image(systemName: "clock").foregroundStyle(.secondary)
            Text("Logger clock \(Fmt.date(deviceTime)) (UTC\(tz >= 0 ? "+" : "")\(tz))").font(.caption).foregroundStyle(.secondary)
            if abs(drift) > 2 || TimeZone.current.secondsFromGMT() / 3600 != tz {
                Text(abs(drift) > 2 ? "\(drift > 0 ? "+" : "−")\(Formatters.duration(abs(drift)))" : "time zone differs")
                    .font(.caption.bold()).foregroundStyle(.orange)
                Button("Sync with Mac") { Task { await app.syncClock() } }.controlSize(.small)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.caption).help("In sync with this Mac")
            }
        }
    }
}

struct NotConnectedView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "cable.connector.horizontal").font(.system(size: 54)).foregroundStyle(.secondary)
            Text("Connect the UT330 data logger").font(.title2.bold())
            Text("Plug the logger into a USB port. It shows “USB” on its display and UNI-T UT330 THC Logger connects automatically – no driver needed.\nWhile connected the logger also appears as the “DATA LOGGER” drive with the PDF/CSV report it generated.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 520)
            HStack {
                Button("Open latest record") { if let f = app.sessions.first { app.selection = .session(f.id) } }.disabled(app.sessions.isEmpty)
                Button("Import CSV…") { app.importCSV() }
                Button("Try the demo logger") { app.enableDemo(true) }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
