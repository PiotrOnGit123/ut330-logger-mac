import AppKit
import LoggerKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when started from `swift run` (no bundle): become a regular foreground app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct THCLoggerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("UNI-T UT330 THC Logger", id: "main") {
            ContentView()
                .environment(app)
                .frame(minWidth: 980, minHeight: 640)
                .onAppear { SelfTest.startIfRequested(app) }
                .onOpenURL { url in if url.isFileURL { app.importFiles([url]) } }
        }
        .defaultSize(width: 1280, height: 860)
        .commands { AppCommands(app: app) }

        Window("Communication log", id: "log") {
            CommunicationLogView().environment(app)
        }
        .defaultSize(width: 760, height: 480)

        Window("UNI-T UT330 THC Logger Help", id: "help") {
            HelpView()
        }
        .defaultSize(width: 720, height: 720)

        Settings {
            PreferencesView().environment(app)
        }

        MenuBarExtra(isInserted: Binding(get: { app.prefs.showMenuBarItem }, set: { app.prefs.showMenuBarItem = $0 })) {
            MenuBarContent().environment(app)
        } label: {
            MenuBarLabel(app: app)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarLabel: View {
    let app: AppModel
    var body: some View {
        if let r = app.deviceSession?.readings.last, app.devicePresent {
            Text("\(Fmt.temp(r.temperature, app.prefs.displayUnit)) \(app.deviceSession?.hasTemperatureOnly == true ? "" : String(format: "%.0f%%", r.humidity))")
        } else {
            Image(systemName: "thermometer.medium")
        }
    }
}

struct AppCommands: Commands {
    let app: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Import CSV…") { app.importCSV() }.keyboardShortcut("o")
        }
        CommandMenu("Logger") {
            Button("Download Data") { Task { await app.download() } }
                .keyboardShortcut("d")
                .disabled(!app.devicePresent || app.busy != nil)
            Button("Refresh") { Task { await app.refresh() } }
                .keyboardShortcut("r")
                .disabled(!app.devicePresent)
            Divider()
            Button("Parameters…") { app.selection = .device; app.showParameters = true }
                .keyboardShortcut(",", modifiers: [.command, .shift])
                .disabled(!app.devicePresent || app.snapshot == nil)
            Button("Synchronise Clock with Mac") { Task { await app.syncClock() } }
                .disabled(!app.devicePresent)
            Divider()
            Button("Stop Recording") { Task { await app.stopRecording() } }
                .disabled(!(app.snapshot?.report.status.isRecording ?? false))
            Divider()
            Toggle("Live Updates", isOn: Binding(get: { app.prefs.liveUpdates }, set: { app.prefs.liveUpdates = $0; app.setLive($0) }))
            Toggle("Demo Logger (no hardware)", isOn: Binding(get: { app.demoMode }, set: { app.enableDemo($0) }))
            Divider()
            Button("Communication Log") { openWindow(id: "log") }.keyboardShortcut("l", modifiers: [.command, .option])
        }
        CommandMenu("Units") {
            Picker("Temperature", selection: Binding(get: { app.prefs.displayUnit }, set: { app.prefs.displayUnit = $0 })) {
                ForEach(TemperatureUnit.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.inline)
        }
        CommandGroup(replacing: .help) {
            Button("UNI-T UT330 THC Logger Help") { openWindow(id: "help") }.keyboardShortcut("?")
        }
    }
}

// MARK: - Menu bar

struct MenuBarContent: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if app.devicePresent, let snap = app.snapshot {
                HStack {
                    Text(snap.info.model).font(.headline)
                    Spacer()
                    StatusPill(status: snap.report.status)
                }
                if let r = app.deviceSession?.readings.last {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(Fmt.temp(r.temperature, app.prefs.displayUnit)).font(.system(size: 28, weight: .semibold)).foregroundStyle(Color.temperature)
                        if app.deviceSession?.hasTemperatureOnly != true {
                            Text(Fmt.hum(r.humidity)).font(.system(size: 22, weight: .semibold)).foregroundStyle(Color.humidity)
                        }
                    }
                    Text("Last reading \(Fmt.date(r.date)) • \(snap.report.count) readings").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("\(snap.report.count) readings on the logger").foregroundStyle(.secondary)
                }
            } else {
                Text("No logger connected").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Open UNI-T UT330 THC Logger") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}

// MARK: - Preferences

struct PreferencesView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var p = app.prefs
        TabView {
            Form {
                Picker("Temperature unit", selection: $p.displayUnit) { ForEach(TemperatureUnit.allCases) { Text($0.name).tag($0) } }
                Toggle("Download readings automatically when the logger is connected", isOn: $p.autoDownload)
                Toggle("Synchronise the logger clock automatically when connected", isOn: $p.autoSyncClock)
                Toggle("Live updates while connected", isOn: Binding(get: { p.liveUpdates }, set: { app.setLive($0) }))
                Stepper("Live update every \(p.livePollSeconds) s", value: $p.livePollSeconds, in: 2...300)
                Toggle("Notify me when a live reading crosses an alarm limit", isOn: $p.alarmNotifications)
                Toggle("Show latest reading in the menu bar", isOn: $p.showMenuBarItem)
            }
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                Picker("CSV separator", selection: $p.csvSeparator) { ForEach(ExportOptions.Separator.allCases) { Text($0.name).tag($0) } }
                Toggle("Decimal comma (e.g. 21,5)", isOn: $p.csvDecimalComma)
                TextField("Date format", text: $p.csvDateFormat)
                Text("Example: \(exampleDate(p.csvDateFormat))").font(.caption).foregroundStyle(.secondary)
                Toggle("Include dew point column", isOn: $p.csvDewPoint)
                Toggle("Include the readings table in PDF reports", isOn: $p.pdfIncludeTable)
                Text("Tip: in Polish Excel use semicolon + decimal comma.").font(.caption).foregroundStyle(.secondary)
            }
            .tabItem { Label("Export", systemImage: "square.and.arrow.up") }

            Form {
                Section("Comfort zone (green band on the chart)") {
                    HStack { Text("Temperature"); Spacer(); num($p.comfortTempLow); Text("–"); num($p.comfortTempHigh); Text("°C") }
                    HStack { Text("Humidity"); Spacer(); num($p.comfortHumLow); Text("–"); num($p.comfortHumHigh); Text("%RH") }
                }
                Section("Chart") {
                    Toggle("Show alarm thresholds", isOn: $p.showThresholds)
                    Toggle("Show comfort zone", isOn: $p.showComfortBand)
                    Toggle("Show dew point", isOn: $p.showDewPoint)
                }
            }
            .tabItem { Label("Chart", systemImage: "chart.xyaxis.line") }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 400)
    }

    private func num(_ b: Binding<Double>) -> some View {
        TextField("", value: b, format: .number.precision(.fractionLength(0...1))).frame(width: 55).multilineTextAlignment(.trailing)
    }
    private func exampleDate(_ f: String) -> String { let d = DateFormatter(); d.dateFormat = f; return d.string(from: Date()) }
}

// MARK: - Communication log

struct CommunicationLogView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List(Array(app.communicationLog.enumerated()), id: \.offset) { i, l in
                    Text(l).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).id(i)
                }
                .onChange(of: app.communicationLog.count) { _, n in proxy.scrollTo(n - 1, anchor: .bottom) }
            }
            Divider()
            HStack {
                Text("\(app.communicationLog.count) lines – raw USB traffic with the logger (for troubleshooting)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Copy all") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(app.communicationLog.joined(separator: "\n"), forType: .string)
                }
                Button("Clear") { app.communicationLog.removeAll() }
            }
            .padding(10)
        }
    }
}

// MARK: - Help

struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("UNI-T UT330 THC Logger").font(.largeTitle.bold())
                Text("A Mac app for the UNI-T UT330 temperature / humidity USB data loggers (UT330THC, UT330TH, UT330T).").foregroundStyle(.secondary)
                Text("Unofficial, open-source app. Not affiliated with or endorsed by UNI-T (Uni-Trend Technology). Product names are used only to describe compatibility.").font(.caption).foregroundStyle(.secondary)
                section("Connecting", """
                Plug the logger into a USB port. The app detects it automatically, reads its status and (by default) downloads all readings. No driver is needed. \
                While connected the logger keeps recording and the app shows new readings live. The logger also shows up as the “DATA LOGGER” drive – its own PDF/CSV report is listed in the sidebar.
                """)
                section("Recording", """
                • New recording – starts a fresh recording immediately (the logger erases its previous record; downloaded data stays in History).
                • Stop – stops the current recording.
                • Start modes (Parameters): Key – hold ▶ for 3 s; Software – starts when you unplug the logger; Scheduled – starts at a fixed date and time.
                • Marks – while recording, hold ▶ for 3 s to store up to 10 marked readings. They appear on the chart (orange flags) and in the Marks tab.
                """)
                section("Parameters", """
                Everything the official Windows software can set: description, logger ID, unit, report language, time zone, the four alarms (mode, threshold, delay), \
                calibration offsets, recording mode (normal / circulatory), sampling interval (10 s – 24 h), start delay, start mode and stop-with-key. \
                Writing also synchronises the logger clock. Every write is verified by reading the values back.
                """)
                section("Chart", """
                Drag across the chart to zoom, double-click to reset, scroll the overview strip to pan. Hover for exact values; click to select the reading in the table. \
                Combined (dual axis) or split view, dew point, thresholds and a comfort band can be toggled.
                """)
                section("Alarms", """
                Single: an alarm is raised when the value stays outside the limit continuously for longer than the delay. \
                Accumulate: when the total time outside the limit exceeds the delay. The logger's own alarm evaluation is shown for downloaded records; for imported files the app computes it.
                """)
                section("MKT", """
                Mean Kinetic Temperature is computed with the standard formula (ΔH/R = 10 000 K). The logger's own (approximate) value is shown next to it.
                """)
                section("History & export", """
                Every download is stored in History (re-downloading the same recording updates the entry). Rename, add notes, delete. \
                Export CSV, Excel, PDF report, chart PNG or JSON – for the whole record or only the visible chart range. Import CSV files written by the logger or by this app (drag & drop works too).
                """)
                section("Troubleshooting", """
                If the logger does not respond, unplug and reconnect it. Logger ▸ Communication Log shows the raw USB traffic. Demo Logger lets you explore the app without hardware.
                """)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func section(_ t: String, _ b: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(t).font(.title3.bold())
            Text(b).fixedSize(horizontal: false, vertical: true)
        }
    }
}
