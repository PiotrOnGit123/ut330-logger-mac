import LoggerKit
import SwiftUI

/// Mirrors the "Parameters" dialog of the official Windows software (Read / Write all logger settings).
struct ParametersSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var s = LoggerSettings()
    @State private var original: LoggerSettings?
    @State private var writing = false
    @State private var confirmWrite = false
    @State private var scheduled = Date().addingTimeInterval(3600)

    private var u: TemperatureUnit { s.unit }
    private var errors: [String] {
        var x = s
        if x.startMode == .scheduled { x.scheduledStart = scheduled }
        return x.validationErrors(allowPastSchedule: scheduleUnchanged)
    }
    /// The schedule stored on the logger is kept as it is (it may already have fired).
    private var scheduleUnchanged: Bool {
        guard let o = original, o.startMode == .scheduled, let d = o.scheduledStart else { return false }
        return s.startMode == .scheduled && d == scheduled
    }
    private var changed: Bool {
        guard let o = original else { return true }
        var x = s
        if x.startMode == .scheduled { x.scheduledStart = scheduled }
        return x != o
    }
    private var recording: Bool { app.snapshot?.report.status.isRecording ?? false }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Logger parameters").font(.title2.bold())
                Spacer()
                if let i = app.snapshot?.info {
                    Text("\(i.model) • S/N \(i.serialNumber)").foregroundStyle(.secondary)
                }
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 10)

            Form {
                Section("Device") {
                    LabeledContent("Model", value: app.snapshot?.info.model ?? "–")
                    LabeledContent("Serial number", value: app.snapshot?.info.serialNumber ?? "–")
                    TextField("Description", text: $s.deviceDescription, prompt: Text("e.g. Warehouse A, fridge 2"))
                        .help("Printed on the logger's PDF report. Up to 32 plain ASCII characters.")
                    HStack {
                        Text("Logger ID")
                        Spacer()
                        TextField("", value: $s.deviceID, format: .number).frame(width: 60).multilineTextAlignment(.trailing)
                        Stepper("", value: $s.deviceID, in: LoggerSettings.deviceIDRange).labelsHidden()
                    }
                    Picker("Temperature unit", selection: $s.unit) { ForEach(TemperatureUnit.allCases) { Text($0.name).tag($0) } }
                    Picker("Report language", selection: $s.reportLanguage) { ForEach(ReportLanguage.allCases) { Text($0.name).tag($0) } }
                        .help("Language of the PDF/CSV report the logger writes onto its USB drive.")
                }

                Section("Clock") {
                    Picker("Time zone", selection: $s.timeZoneOffsetHours) {
                        ForEach(-12...14, id: \.self) { h in Text("UTC\(h >= 0 ? "+" : "")\(h)").tag(h) }
                    }
                    LabeledContent("Logger time") {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            let drift = app.snapshot.flatMap { sn in sn.info.deviceTime.map { $0.timeIntervalSince(sn.readAt) } } ?? 0
                            Text(app.snapshot?.info.deviceTime == nil ? "–" : Fmt.date(ctx.date.addingTimeInterval(drift)))
                                .monospacedDigit()
                        }
                    }
                    LabeledContent("This Mac") {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in Text(Fmt.date(ctx.date)).monospacedDigit() }
                    }
                    Text("Writing the parameters also sets the logger clock to this Mac's time.").font(.caption).foregroundStyle(.secondary)
                }

                Section("Alarms") {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                        GridRow {
                            Text("Alarm").bold()
                            Text("Mode").bold()
                            Text("Threshold").bold()
                            Text("Delay (h : min : s)").bold()
                        }
                        ForEach(AlarmKind.allCases) { k in
                            GridRow {
                                Text(k.name)
                                Picker("", selection: $s.alarms[k.rawValue].mode) { ForEach(AlarmMode.allCases) { Text($0.name).tag($0) } }
                                    .labelsHidden().frame(width: 120)
                                HStack(spacing: 4) {
                                    TextField("", value: thresholdBinding(k), format: .number.precision(.fractionLength(0...2)))
                                        .frame(width: 70).multilineTextAlignment(.trailing)
                                    Text(k.isTemperature ? u.symbol : "%RH").foregroundStyle(.secondary)
                                }
                                DelayEditor(seconds: $s.alarms[k.rawValue].delaySeconds)
                            }
                        }
                    }
                    Text("Single: alarm after one continuous period above/below the limit longer than the delay. Accumulate: alarm when the total time outside the limit exceeds the delay. Temperature −30…70 °C, humidity 0…99.9 %RH.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("Calibration") {
                    HStack {
                        Text("Temperature offset")
                        Spacer()
                        TextField("", value: $s.temperatureAdjust, format: .number.precision(.fractionLength(1))).frame(width: 60).multilineTextAlignment(.trailing)
                        Text("°C").foregroundStyle(.secondary)
                        Stepper("", value: $s.temperatureAdjust, in: LoggerSettings.adjustRange, step: 0.1).labelsHidden()
                    }
                    HStack {
                        Text("Humidity offset")
                        Spacer()
                        TextField("", value: $s.humidityAdjust, format: .number.precision(.fractionLength(1))).frame(width: 60).multilineTextAlignment(.trailing)
                        Text("%RH").foregroundStyle(.secondary)
                        Stepper("", value: $s.humidityAdjust, in: LoggerSettings.adjustRange, step: 0.1).labelsHidden()
                    }
                    Text("Added by the logger to every new reading (−6.0 … +6.0).").font(.caption).foregroundStyle(.secondary)
                }

                Section("Recording") {
                    Picker("Recording mode", selection: $s.recordingMode) { ForEach(RecordingMode.allCases) { Text($0.name).tag($0) } }
                    LabeledContent("Sampling interval") {
                        HStack {
                            IntervalEditor(seconds: $s.intervalSeconds)
                            Menu("Presets") {
                                ForEach([10, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 21600, 86400], id: \.self) { v in
                                    Button(Formatters.duration(v)) { s.intervalSeconds = v }
                                }
                            }.fixedSize()
                        }
                    }
                    LabeledContent("Memory lasts") {
                        Text("\(LoggerSettings.capacity) readings ≈ \(Formatters.duration(LoggerSettings.capacity * max(s.intervalSeconds, 1)))")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Start delay")
                        Spacer()
                        TextField("", value: $s.startDelayMinutes, format: .number).frame(width: 50).multilineTextAlignment(.trailing)
                        Text("min").foregroundStyle(.secondary)
                        Stepper("", value: $s.startDelayMinutes, in: LoggerSettings.startDelayRange).labelsHidden()
                    }
                    Picker("Start mode", selection: $s.startMode) { ForEach(StartMode.allCases) { Text($0.name).tag($0) } }
                    if s.startMode == .scheduled {
                        DatePicker("Start at", selection: $scheduled, displayedComponents: [.date, .hourAndMinute])
                        if scheduleUnchanged && scheduled <= Date() {
                            Text("This scheduled start already happened (\(Fmt.date(scheduled))) and is left unchanged. Pick a future time to schedule a new recording.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if recording {
                            Label("At the scheduled time the logger starts a new recording and erases the current one.", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                    Toggle("Allow stopping the recording with the logger's key", isOn: $s.stopWithKey)
                }

                if !errors.isEmpty {
                    Section {
                        ForEach(errors, id: \.self) { e in Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                    }
                }
                if recording && startSettingsChanged {
                    Section {
                        Label("The logger is recording. Interval, recording mode and start settings take effect for the next recording.", systemImage: "info.circle")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Button("Read from logger") { Task { await app.refresh(); load() } }
                Button("Defaults") { let tz = s.timeZoneOffsetHours; s = LoggerSettings(); s.timeZoneOffsetHours = tz }
                    .help("Factory-like defaults: 60 s interval, key start, thresholds 40/−10 °C and 80/30 %RH")
                Spacer()
                if writing { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Write to logger") { confirmWrite = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!errors.isEmpty || writing || app.snapshot == nil)
            }
            .padding(16)
        }
        .frame(width: 640, height: 720)
        .onAppear(perform: load)
        .confirmationDialog("Write these parameters to the logger?", isPresented: $confirmWrite) {
            Button("Write") { Task { await write() } }
        } message: {
            Text(changed ? "The logger clock is synchronised at the same time." : "Nothing changed – the clock will be synchronised.")
        }
    }

    private var startSettingsChanged: Bool {
        guard let o = original else { return false }
        return o.intervalSeconds != s.intervalSeconds || o.recordingMode != s.recordingMode || o.startMode != s.startMode || o.startDelayMinutes != s.startDelayMinutes
    }

    private func load() {
        guard let snap = app.snapshot else { return }
        s = snap.settings
        if let d = s.scheduledStart, s.startMode == .scheduled || d > Date() { scheduled = d }
        else { scheduled = Calendar.current.date(bySetting: .second, value: 0, of: Date().addingTimeInterval(3600)) ?? Date().addingTimeInterval(3600) }
        s.scheduledStart = s.startMode == .scheduled ? scheduled : nil
        original = s
    }

    private func write() async {
        writing = true
        var x = s
        x.scheduledStart = x.startMode == .scheduled ? scheduled : nil
        let ok = await app.writeSettings(x)
        writing = false
        if ok {
            app.alert = AlertItem(title: "Parameters written", message: "All parameters were written and verified by reading them back.")
            dismiss()
        }
    }

    private func thresholdBinding(_ k: AlarmKind) -> Binding<Double> {
        Binding(
            get: {
                let v = s.alarms[k.rawValue].threshold
                return k.isTemperature ? (u.fromCelsius(v) * 100).rounded() / 100 : v
            },
            set: { nv in s.alarms[k.rawValue].threshold = k.isTemperature ? (u.toCelsius(nv) * 100).rounded() / 100 : (nv * 10).rounded() / 10 }
        )
    }
}

/// h : min : s editor for alarm delays.
struct DelayEditor: View {
    @Binding var seconds: Int
    var body: some View {
        HStack(spacing: 2) {
            field(seconds / 3600, max: 10) { seconds = clamp($0 * 3600 + seconds % 3600) }
            Text(":")
            field((seconds % 3600) / 60, max: 59) { seconds = clamp(seconds / 3600 * 3600 + $0 * 60 + seconds % 60) }
            Text(":")
            field(seconds % 60, max: 59) { seconds = clamp(seconds / 60 * 60 + $0) }
        }
    }
    private func clamp(_ v: Int) -> Int { min(max(v, 0), LoggerSettings.alarmDelayRange.upperBound) }
    private func field(_ v: Int, max m: Int, set: @escaping (Int) -> Void) -> some View {
        TextField("", value: Binding(get: { v }, set: { set(min(max($0, 0), m)) }), format: .number)
            .frame(width: 34).multilineTextAlignment(.trailing)
    }
}

/// h : min : s editor for the sampling interval (multiple of 5 s, 10 s … 24 h).
struct IntervalEditor: View {
    @Binding var seconds: Int
    var body: some View {
        HStack(spacing: 2) {
            part(seconds / 3600, "h", max: 24) { seconds = $0 * 3600 + seconds % 3600 }
            part((seconds % 3600) / 60, "min", max: 59) { seconds = seconds / 3600 * 3600 + $0 * 60 + seconds % 60 }
            part(seconds % 60, "s", max: 55) { seconds = seconds / 60 * 60 + $0 / 5 * 5 }
        }
    }
    private func part(_ v: Int, _ unit: String, max m: Int, set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 2) {
            TextField("", value: Binding(get: { v }, set: { set(min(max($0, 0), m)) }), format: .number)
                .frame(width: 38).multilineTextAlignment(.trailing)
            Text(unit).foregroundStyle(.secondary).padding(.trailing, 4)
        }
    }
}
