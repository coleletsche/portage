// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

private let accent = Color(red: 0.025, green: 0.53, blue: 0.49)

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    static var transferring = false
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Self.transferring { NSSound.beep(); return .terminateCancel }
        return .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main struct Portage: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Window("Portage", id: "main") {
            TransferView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 590, height: 555)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

private func defaultFolder() -> String {
    let date = DateFormatter()
    date.locale = Locale(identifier: "en_US_POSIX")
    date.dateFormat = "yyyy-MM-dd HH.mm.ss"
    return "From Mac " + date.string(from: Date())
}

private struct TransferView: View {
    @State private var sources = [URL]()
    @State private var drives = [Drive]()
    @State private var selected: UInt64?
    @State private var folder = defaultFolder()
    @State private var targeted = false
    @State private var scanning = false
    @State private var pending: Drive?
    @State private var help = false
    @State private var problem: String?
    @State private var progress: ProgressUpdate?
    @State private var result: URL?
    @State private var resultText = ""
    @State private var refreshID = 0
    private var busy: Bool { progress != nil }
    private var drive: Drive? { drives.first { $0.id == selected } }
    private let notifications = NSWorkspace.shared.notificationCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Portage").font(.system(size: 24, weight: .bold, design: .rounded))
                        Text("1.0.3").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Copy files from your Mac to NTFS").foregroundStyle(.secondary)
                }
                Spacer()
                Button { help.toggle() } label: { Image(systemName: "questionmark.circle").font(.title2) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("How transfers work")
                    .popover(isPresented: $help) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("How transfers work").font(.headline)
                            Text("Connect an external NTFS drive that appears in Finder. Add local files or folders and give the new folder a unique name.")
                            Text("Portage temporarily unmounts the volume and may ask for administrator access. Keep it plugged in until verification finishes. Eject it in Finder before disconnecting.")
                            Text("Only file contents and folders are copied. Mac permissions, tags, resource forks and links aren’t transferred. Keep backups and use a spare drive for your first test.")
                            Text("Portage 1.0.3  ·  NTFS-3G 2026.12.17  ·  GPL v2+").font(.caption).foregroundStyle(.secondary)
                        }.padding(20).frame(width: 340).fixedSize(horizontal: false, vertical: true)
                    }
            }
            VStack(spacing: 16) {
                queue
                destination
            }.disabled(busy)
            Divider()
            HStack(spacing: 14) {
                if let progress {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(progress.stage).fontWeight(.medium)
                            Text(progress.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if let fraction = progress.fraction { Text(fraction, format: .percent).monospacedDigit() }
                        }
                        ProgressView(value: progress.fraction).progressViewStyle(.linear)
                        Text("Keep the drive connected.").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    if let result {
                        VStack(alignment: .leading, spacing: 3) {
                            Label(resultText, systemImage: "checkmark.circle.fill").foregroundStyle(accent)
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result]) }
                                .buttonStyle(.link)
                        }
                    } else {
                        Label("Originals stay on your Mac.\nEvery copy is verified.", systemImage: "checkmark.shield")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button { pending = drive } label: {
                        Label("Copy to Drive", systemImage: "arrow.right").frame(minWidth: 126)
                    }
                    .controlSize(.large).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(sources.isEmpty || drive == nil || folder.isEmpty || scanning)
                }
            }.frame(minHeight: 50)
        }
        .padding(.horizontal, 26).padding(.top, 12).padding(.bottom, 20)
        .frame(minWidth: 530, minHeight: 520)
        .tint(accent)
        .windowDismissBehavior(busy ? .disabled : .enabled)
        .onAppear { refresh() }
        .onReceive(notifications.publisher(for: NSWorkspace.didMountNotification)) { _ in refresh() }
        .onReceive(notifications.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refresh() }
        .alert("Copy to \(pending?.name ?? "drive")?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { target in
            Button("Cancel", role: .cancel) {}
            Button("Copy") { transfer(to: target) }
        } message: { target in
            Text("Portage will temporarily unmount \(target.device) and create “\(folder)”. Close open files on the drive and keep it connected. macOS may ask you to allow removable volumes and authorize authopen for this drive.")
        }
        .alert("Transfer unavailable", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    private var queue: some View {
        VStack(spacing: 8) {
            HStack {
                Text(sources.isEmpty ? "Files and folders" : "Selected items (\(sources.count))").font(.headline)
                Spacer()
                if !sources.isEmpty {
                    Button("Clear") { sources.removeAll() }.buttonStyle(.plain).foregroundStyle(.secondary)
                    Button("Add…", systemImage: "plus", action: choose)
                }
            }.frame(height: 24)
            ZStack {
                RoundedRectangle(cornerRadius: 15).fill(accent.opacity(targeted ? 0.15 : 0.045))
                if sources.isEmpty {
                    VStack(spacing: 9) {
                        Image(systemName: "folder.badge.plus").font(.system(size: 38, weight: .medium))
                            .symbolRenderingMode(.hierarchical).foregroundStyle(accent)
                        Text("Drop files or folders here").font(.system(size: 16, weight: .semibold))
                        Button("Choose Files…", action: choose).controlSize(.regular)
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(sources, id: \.self) { url in
                                HStack(spacing: 10) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 26, height: 26)
                                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
                                    Spacer()
                                    Button { sources.removeAll { $0 == url } } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                    }.buttonStyle(.plain).accessibilityLabel("Remove \(url.lastPathComponent)")
                                }.padding(.horizontal, 14).frame(height: 40)
                            }
                        }
                    }.padding(.vertical, 6)
                }
            }
            .frame(minHeight: 142)
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(accent.opacity(targeted ? 1 : 0.45),
                     style: StrokeStyle(lineWidth: 1.4, dash: sources.isEmpty || targeted ? [6, 5] : [])))
            .contentShape(Rectangle())
            .dropDestination(for: URL.self) { urls, _ in
                guard !busy, urls.allSatisfy(\.isFileURL) else { return false }
                add(urls)
                return true
            } isTargeted: { targeted = $0 }
        }
    }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Destination").font(.headline)
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "externaldrive.fill").font(.title).foregroundStyle(accent).frame(width: 30)
                    if drives.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(scanning ? "Looking for drives…" : "No external NTFS drive found").fontWeight(.medium)
                            Text("Connect a drive that appears in Finder.").font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            Picker("Drive", selection: $selected) {
                                if selected == nil { Text("Select a drive").tag(nil as UInt64?) }
                                ForEach(drives) { d in Text("\(d.name)  ·  \(d.device)").tag(Optional(d.id)) }
                            }.labelsHidden().frame(maxWidth: 320)
                            if let drive {
                                Text("NTFS  ·  \(ByteCountFormatter.string(fromByteCount: drive.free, countStyle: .file)) available")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer()
                    Button(action: refresh) { Image(systemName: "arrow.clockwise") }.help("Refresh drives").disabled(scanning)
                }
                Divider()
                HStack(spacing: 12) {
                    Image(systemName: "folder").font(.title3).foregroundStyle(.secondary).frame(width: 30)
                    Text("New folder")
                    TextField("Folder name", text: $folder).textFieldStyle(.roundedBorder)
                }
            }.padding(14).background(.background, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    private func add(_ urls: [URL]) {
        result = nil
        for url in urls where !sources.contains(url) { sources.append(url) }
    }

    private func refresh() {
        guard !busy else { return }
        refreshID += 1
        let generation = refreshID
        scanning = true
        Task {
            let found = await Task.detached { Result { try Drive.available() } }.value
            guard refreshID == generation else { return }
            scanning = false
            do {
                drives = try found.get()
                if drive == nil { selected = drives.count == 1 ? drives[0].id : nil }
                if let result, !FileManager.default.fileExists(atPath: result.path) { self.result = nil }
            } catch { drives = []; selected = nil; problem = error.localizedDescription }
        }
    }

    private func transfer(to target: Drive) {
        let urls = sources, name = folder
        progress = .init(stage: "Preparing files")
        AppDelegate.transferring = true
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                              reason: "Copying files to NTFS")
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Result { () -> (URL, Int) in
                let plan = try Plan(sources: urls, folder: name, excluding: target.mount)
                let location = try target.transfer(plan) { step in
                    DispatchQueue.main.async { progress = step }
                }
                return (location, plan.files)
            }
            DispatchQueue.main.async {
                ProcessInfo.processInfo.endActivity(activity)
                AppDelegate.transferring = false
                progress = nil
                do {
                    let (location, count) = try outcome.get()
                    result = location
                    resultText = count == 0 ? "Folders copied" : "\(count) \(count == 1 ? "file" : "files") verified"
                    sources.removeAll()
                    folder = defaultFolder()
                } catch { problem = error.localizedDescription }
                refresh()
            }
        }
    }
}
