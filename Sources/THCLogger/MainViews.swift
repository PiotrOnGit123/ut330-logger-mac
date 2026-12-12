import AppKit
import LoggerKit
import QuickLookUI
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            DetailRouter()
        }
        .overlay(alignment: .bottom) {
            if let b = app.busy { BusyBanner(busy: b).padding(.bottom, 16) }
        }
        .alert(item: $app.alert) { a in
            Alert(title: Text(a.title), message: Text(a.message))
        }
        .sheet(isPresented: $app.showParameters) {
            ParametersSheet()
        }
        .onAppear { app.start() }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url, url.pathExtension.lowercased() == "csv" { Task { @MainActor in app.importFiles([url]) } }
                }
            }
            return true
        }
    }
}

struct BusyBanner: View {
    let busy: BusyState
    @Environment(AppModel.self) private var app
    var body: some View {
        HStack(spacing: 12) {
            if let p = busy.progress {
                ProgressView(value: p).frame(width: 180)
                Text("\(Int(p * 100)) %").monospacedDigit().frame(width: 44, alignment: .trailing)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(busy.message)
            if busy.cancellable { Button("Cancel") { app.cancelBusy() }.controlSize(.small) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(radius: 6)
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""
    @State private var renaming: SessionSummary?
    @State private var newName = ""
    @State private var confirmDeleteAll = false

    var body: some View {
        @Bindable var app = app
        List(selection: $app.selection) {
            Section("Logger") {
                DeviceRow().tag(SidebarItem.device)
            }
            Section {
                ForEach(filtered) { s in
                    HistoryRow(s: s)
                        .tag(SidebarItem.session(s.id))
                        .contextMenu {
                            Button("Rename…") { newName = s.name; renaming = s }
                            Button("Delete", role: .destructive) { app.delete([s.id]) }
                        }
                }
                if app.sessions.isEmpty {
                    Text("Downloaded and imported records appear here.").font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                HStack {
                    Text("History")
                    Spacer()
                    Menu {
                        Button("Import CSV…") { app.importCSV() }
                        Divider()
                        Button("Delete all history…", role: .destructive) { confirmDeleteAll = true }.disabled(app.sessions.isEmpty)
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
            if !app.driveFiles.isEmpty {
                Section("Logger drive (DATA LOGGER)") {
                    ForEach(app.driveFiles) { f in
                        Label(f.url.lastPathComponent, systemImage: f.isPDF ? "doc.richtext" : "tablecells")
                            .lineLimit(1)
                            .tag(SidebarItem.driveFile(f.url))
                            .contextMenu {
                                Button("Open") { NSWorkspace.shared.open(f.url) }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f.url]) }
                                if !f.isPDF { Button("Import into History") { app.importFiles([f.url]) } }
                            }
                    }
                }
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Search history")
        .onChange(of: app.selection) { _, sel in
            if case .session(let id) = sel { app.loadSession(id) }
        }
        .onDeleteCommand {
            if case .session(let id) = app.selection { app.delete([id]) }
        }
        .sheet(item: $renaming) { s in
            VStack(alignment: .leading, spacing: 12) {
                Text("Rename record").font(.headline)
                TextField("Name", text: $newName).frame(width: 320).onSubmit { app.rename(s.id, to: newName); renaming = nil }
                HStack { Spacer(); Button("Cancel") { renaming = nil }; Button("Rename") { app.rename(s.id, to: newName); renaming = nil }.keyboardShortcut(.defaultAction) }
            }.padding(20)
        }
        .confirmationDialog("Delete all \(app.sessions.count) records from History?", isPresented: $confirmDeleteAll) {
            Button("Delete all", role: .destructive) { app.deleteAllHistory() }
        } message: { Text("This only removes the copies stored on this Mac. It cannot be undone.") }
    }

    private var filtered: [SessionSummary] {
        search.isEmpty ? app.sessions : app.sessions.filter { $0.name.localizedCaseInsensitiveContains(search) || ($0.serial ?? "").localizedCaseInsensitiveContains(search) }
    }
}

struct DeviceRow: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: app.devicePresent ? "sensor.fill" : "sensor")
                .foregroundStyle(app.devicePresent ? Color.accentColor : .secondary)
                .font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.demoMode ? "Demo logger" : (app.snapshot?.info.model ?? "UT330THC"))
                Group {
                    if !app.devicePresent { Text("Not connected") }
                    else if let s = app.snapshot { Text(s.report.status.name + (s.report.status.isRecording ? " • \(s.report.count)" : "")) }
                    else { Text("Connecting…") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if app.snapshot?.report.status.isRecording == true {
                Circle().fill(.green).frame(width: 8, height: 8).help("Recording")
            }
            if app.snapshot?.alarms.contains(where: \.triggered) == true {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).help("Alarm")
            }
        }
    }
}

struct HistoryRow: View {
    let s: SessionSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: s.source == .imported ? "doc.text" : (s.source == .demo ? "wand.and.stars" : "chart.xyaxis.line"))
                    .foregroundStyle(.secondary).font(.caption)
                Text(s.name).lineLimit(1)
                if s.alarm { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.caption) }
            }
            Text("\(s.count) readings • \(s.firstDate.map { Fmt.dateTimeShort.string(from: $0) } ?? "–")")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Detail

struct DetailRouter: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        switch app.selection {
        case .device, .none:
            DeviceView()
        case .session(let id):
            if let s = app.openSession, s.id == id {
                SessionDetailView(session: s)
                    .navigationTitle(s.name)
                    .navigationSubtitle("\(s.readings.count) readings")
                    .toolbar { SessionToolbar(session: s) }
            } else {
                ProgressView()
            }
        case .driveFile(let url):
            DriveFileView(url: url)
        }
    }
}

struct SessionToolbar: ToolbarContent {
    let session: LoggerSession
    @Environment(AppModel.self) private var app
    var body: some ToolbarContent {
        ToolbarItemGroup {
            UnitPicker()
            ExportMenu(session: session)
        }
    }
}

struct UnitPicker: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        Picker("Unit", selection: Binding(get: { app.prefs.displayUnit }, set: { app.prefs.displayUnit = $0 })) {
            Text("°C").tag(TemperatureUnit.celsius)
            Text("°F").tag(TemperatureUnit.fahrenheit)
        }
        .pickerStyle(.segmented)
        .help("Display unit")
    }
}

struct DriveFileView: View {
    let url: URL
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(url.lastPathComponent, systemImage: url.pathExtension.lowercased() == "pdf" ? "doc.richtext" : "tablecells").font(.headline)
                Spacer()
                if url.pathExtension.lowercased() == "csv" {
                    Button("Import into History") { app.importFiles([url]) }
                }
                Button("Copy to Mac…") { copy() }
                Button("Open") { NSWorkspace.shared.open(url) }
            }
            .padding(10)
            Divider()
            QuickLookPreview(url: url)
        }
        .navigationTitle("Logger drive")
    }

    private func copy() {
        let p = NSSavePanel()
        p.nameFieldStringValue = url.lastPathComponent
        guard p.runModal() == .OK, let dest = p.url else { return }
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.copyItem(at: url, to: dest) } catch {
            app.alert = AlertItem(title: "Copy failed", message: error.localizedDescription)
        }
    }
}

struct QuickLookPreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let v = QLPreviewView(frame: .zero, style: .normal)!
        v.autostarts = true
        v.previewItem = url as NSURL
        return v
    }
    func updateNSView(_ v: QLPreviewView, context: Context) {
        if (v.previewItem as? NSURL) as URL? != url { v.previewItem = url as NSURL }
    }
}
