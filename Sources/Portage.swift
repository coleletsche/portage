// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

private let accent = Color(red: 0, green: 0.47, blue: 0.43)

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
        .defaultSize(width: 610, height: 585)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

private func defaultFolder() -> String {
    let date = DateFormatter()
    date.locale = Locale(identifier: "en_US_POSIX")
    date.dateFormat = "yyyy-MM-dd HH.mm.ss"
    return "From Mac " + date.string(from: Date())
}

@MainActor private final class FolderPickerDelegate: NSObject, NSOpenSavePanelDelegate {
    let mount: URL
    init(mount: URL) { self.mount = mount }

    func panel(_ sender: Any, validate url: URL) throws {
        _ = try Destination(selecting: url, on: mount)
    }
}

private struct ScanRequest: Equatable {
    let sources: [URL]
    let revision: Int
}

private struct TransferView: View {
    @State private var sources = [URL]()
    @State private var drives = [Drive]()
    @State private var selected: UInt64?
    @State private var parent = Destination.root
    @AppStorage("createSubfolder") private var createSubfolder = false
    @State private var folder = defaultFolder()
    @State private var targeted = false
    @State private var scanning = false
    @State private var pending: Drive?
    @AppStorage("skipLinksWithoutAsking") private var skipWithoutAsking = false
    @State private var rememberSkip = false
    @State private var completedRequest: ScanRequest?
    @State private var scanResult: Result<SourceScan, Error>?
    private var request: ScanRequest { ScanRequest(sources: sources, revision: rescanID) }
    private var scan: SourceScan? {
        guard completedRequest == request else { return nil }
        return try? scanResult?.get()
    }
    private var sourceError: String? {
        guard completedRequest == request, case .failure(let error) = scanResult else { return nil }
        return error.localizedDescription
    }
    @State private var skippedLinks = [String]()
    @State private var showReport = false
    @State private var help = false
    @State private var problem: String?
    @State private var progress: ProgressUpdate?
    @State private var result: URL?
    @State private var copiedItems = [URL]()
    @State private var resultText = ""
    @State private var refreshID = 0
    @State private var rescanID = 0
    @State private var collision: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var naming: Bool
    private var busy: Bool { progress != nil }
    private var drive: Drive? { drives.first { $0.id == selected } }
    private let notifications = NSWorkspace.shared.notificationCenter
    private var ink: Color { scheme == .dark ? Color(red: 0.29, green: 0.88, blue: 0.77) : Color(red: 0, green: 0.40, blue: 0.36) }
    private var muted: Color { Color.primary.opacity(scheme == .dark ? 0.72 : 0.65) }
    private var panel: Color { Color.primary.opacity(scheme == .dark ? 0.044 : 0.026) }
    private var border: Color { Color.primary.opacity(0.105) }
    private var ready: Bool {
        !sources.isEmpty && drive != nil && !scanning && issue == nil
    }
    private var newFolder: String? { createSubfolder ? folder : nil }
    private var outputComponents: [String] { parent.components + (newFolder.map { [$0] } ?? []) }
    private var folderError: String? {
        guard let folder = newFolder else { return nil }
        if folder.isEmpty { return "Name the new folder." }
        if (try? Plan.validate(folder)) == nil { return "Use a Windows-compatible folder name." }
        return nil
    }
    private var issue: String? { sourceError ?? folderError ?? collision }
    private var destinationCheck: DestinationCheck? {
        guard let mount = drive?.mount, !sources.isEmpty, !busy, result == nil,
              !scanning, folderError == nil, sourceError == nil else { return nil }
        return DestinationCheck(directory: parent.url(on: mount), names: newFolder.map { [$0] } ?? scan?.topLevelNames ?? [])
    }

    var body: some View {
        VStack(spacing: 18) {
            header
            if let progress {
                activity(progress)
            } else if let result {
                completion(result)
            } else {
                queue
                destination
                footer
            }
        }
        .padding(.horizontal, 26).padding(.top, 10).padding(.bottom, 22)
        .frame(minWidth: 530, minHeight: 540)
        .tint(ink)
        .windowDismissBehavior(busy ? .disabled : .enabled)
        .onAppear { refresh() }
        .onReceive(notifications.publisher(for: NSWorkspace.didMountNotification)) { _ in refresh() }
        .onReceive(notifications.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refresh() }
        .onChange(of: selected) { _, _ in parent = .root }
        .task(id: request) { [request] in await summarize(request) }
        .task(id: destinationCheck) {
            collision = nil
            guard let check = destinationCheck else { return }
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) { try check.firstConflict() }
            let conflict = try? await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            if !Task.isCancelled { collision = conflict }
        }
        .sheet(item: $pending) { target in
            if selected != target.id || issue != nil {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Transfer unavailable").font(.headline)
                    Text(issue ?? "The drive changed. Choose a destination again.")
                    HStack {
                        Spacer()
                        Button("Back") { pending = nil }.keyboardShortcut(.cancelAction)
                    }
                }.padding(24).frame(width: 420)
            } else if let scan {
                confirmation(target, scan: scan)
            } else {
                preparation
            }
        }
        .sheet(isPresented: $showReport) {
            VStack(alignment: .leading, spacing: 14) {
                Text(linkCount(skippedLinks.count) + " skipped").font(.title2.bold())
                linkList(skippedLinks)
                HStack {
                    Spacer()
                    Button("Done") { showReport = false }.keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width: 490)
        }
        .alert("Portage", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    private func linkCount(_ count: Int) -> String {
        count == 1 ? "1 symbolic link" : "\(count) symbolic links"
    }

    private func linkList(_ paths: [String]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(paths.indices, id: \.self) { index in
                    Text(verbatim: paths[index]).font(.callout.monospaced())
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }.frame(height: min(190, CGFloat(paths.count) * 44 + 24))
            .background(panel, in: RoundedRectangle(cornerRadius: 10))
    }

    private var preparation: some View {
        HStack(spacing: 16) {
            ProgressView().controlSize(.small)
            Text("Preparing transfer…").font(.headline)
            Spacer()
            Button("Cancel") { pending = nil }.keyboardShortcut(.cancelAction)
        }.padding(24).frame(width: 420)
    }

    private func confirmation(_ target: Drive, scan: SourceScan) -> some View {
        let previewLinks = scan.skippedLinks
        let review = !previewLinks.isEmpty && !skipWithoutAsking
        let path = ([target.name] + outputComponents).joined(separator: "  ›  ")
        return VStack(alignment: .leading, spacing: 14) {
            Text(review ? "Skip \(linkCount(previewLinks.count)) and copy?" : "Copy to \(target.name)?")
                .font(.title2.bold())
            Label(path, systemImage: "externaldrive.fill").fontWeight(.medium).foregroundStyle(ink)
            Text(summary(scan)).foregroundStyle(muted).monospacedDigit()
            if review {
                Text("Portage skips symbolic links without following them. Other files and folders will copy as usual.")
                linkList(previewLinks)
                Toggle("Remember my choice", isOn: $rememberSkip).toggleStyle(.checkbox)
                if rememberSkip {
                    Text("Future transfers will skip links automatically. Change this in Help (?).")
                        .font(.callout).foregroundStyle(muted)
                }
            }
            Text("Close open files on the drive. It will briefly disappear from Finder. Keep it connected until verification finishes.")
                .foregroundStyle(muted)
            HStack {
                Spacer()
                Button("Cancel") { pending = nil }.keyboardShortcut(.cancelAction)
                Button(review ? "Skip Links & Copy" : "Copy") {
                    pending = nil
                    if review && rememberSkip { skipWithoutAsking = true }
                    transfer(to: target, scan: scan)
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(accent)
                    .disabled(selected != target.id || !ready)
            }.controlSize(.large)
        }.padding(24).frame(width: 490).fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
            Text("Portage").font(.system(size: 21, weight: .bold, design: .rounded))
            Spacer()
            Button { help.toggle() } label: {
                Image(systemName: "questionmark.circle").font(.system(size: 17)).frame(width: 28, height: 28)
            }
            .buttonStyle(.plain).foregroundStyle(muted).help("How transfers work")
            .accessibilityLabel("How transfers work")
            .popover(isPresented: $help) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Copying to NTFS").font(.headline)
                    Text("Use Browse to choose a destination. Copy items directly into that folder, or select New folder to create a subfolder there.")
                    Text("If a name already exists, the transfer stops before copying. Portage never replaces files or merges folders.")
                    Text("If macOS asks, allow removable volumes and authorize authopen for the selected drive. Keep it connected while Portage copies and verifies the files.")
                    Text("Only file contents and folders are copied. Links, Mac permissions, tags and resource forks aren’t transferred.")
                    Toggle("Skip symbolic links without asking", isOn: $skipWithoutAsking)
                        .toggleStyle(.checkbox)
                    Text("Portage \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")  ·  NTFS-3G 2026.12.17  ·  GPL v2+")
                        .font(.caption).foregroundStyle(muted)
                }.padding(20).frame(width: 336).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var queue: some View {
        Group {
            if sources.isEmpty {
                Button(action: choose) {
                    VStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(for: .folder))
                            .resizable().frame(width: 66, height: 66)
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 23, weight: .semibold))
                                    .symbolRenderingMode(.palette).foregroundStyle(.white, accent)
                                    .background(.white, in: Circle()).offset(x: 3, y: -2)
                            }
                            .scaleEffect(targeted && !reduceMotion ? 1.12 : 1)
                        Text(targeted ? "Release to add" : "Drop files or folders here")
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                        Text("Choose Files…").fontWeight(.medium).foregroundStyle(ink)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LinearGradient(colors: [ink.opacity(targeted ? 0.16 : 0.055), ink.opacity(0.018)],
                                               startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 18))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).keyboardShortcut("o").accessibilityLabel("Choose files or folders")
            } else {
                VStack(spacing: 5) {
                    HStack(spacing: 12) {
                        Text(sources.count == 1 ? "1 item" : "\(sources.count) items").font(.headline)
                        Spacer()
                        Button("Clear") { sources.removeAll() }.buttonStyle(.plain).foregroundStyle(muted)
                        Button("Add…", systemImage: "plus", action: choose).keyboardShortcut("o")
                    }.padding(.horizontal, 14).frame(height: 40)
                    Divider()
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(sources, id: \.self) { url in
                                HStack(spacing: 10) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                        .resizable().frame(width: 28, height: 28)
                                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
                                    Spacer()
                                    Button { sources.removeAll { $0 == url } } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(muted)
                                            .frame(width: 26, height: 26).contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityLabel("Remove \(url.lastPathComponent)")
                                }.padding(.horizontal, 14).frame(height: 42)
                            }
                        }
                    }
                }.padding(.vertical, 5).background(panel, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .frame(minHeight: 170)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(targeted ? ink : sources.isEmpty ? ink.opacity(0.44) : border,
                 style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: sources.isEmpty || targeted ? [6, 5] : [])))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: targeted)
        .dropDestination(for: URL.self) { urls, _ in
            guard !busy, urls.allSatisfy(\.isFileURL) else { return false }
            add(urls)
            return true
        } isTargeted: { targeted = $0 }
    }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Destination").font(.headline)
                Spacer()
                Picker("Copy mode", selection: $createSubfolder) {
                    Text("Copy directly").tag(false)
                    Text("New folder").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise").frame(width: 26, height: 26)
                }.buttonStyle(.plain).foregroundStyle(muted).disabled(scanning)
                    .help("Refresh drives").accessibilityLabel("Refresh drives")
            }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "externaldrive.fill").font(.system(size: 20))
                        .foregroundStyle(ink).frame(width: 38, height: 38)
                        .background(ink.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
                    if drives.isEmpty {
                        Text(scanning ? "Looking for drives…" : "Connect an NTFS drive").fontWeight(.medium)
                        Spacer()
                    } else {
                        Menu {
                            ForEach(drives) { option in
                                Button { selected = option.id } label: {
                                    let label = "\(option.name)  ·  \(option.device)"
                                    if option.id == selected { Label(label, systemImage: "checkmark") }
                                    else { Text(label) }
                                }
                            }
                        } label: {
                            HStack(spacing: 7) {
                                Text(drive?.name ?? "Select a drive").fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(muted)
                            }
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
                            .help(drive.map { "\($0.name)  ·  \($0.device)" } ?? "Select a drive")
                        Spacer(minLength: 0)
                        if let drive {
                            Text("\(Self.size(drive.free)) free").foregroundStyle(muted).monospacedDigit().fixedSize()
                        }
                    }
                }.frame(height: 60)
                Divider()
                HStack(spacing: 10) {
                    Text("Save in").foregroundStyle(muted).frame(width: 74, alignment: .leading)
                    Image(systemName: "folder.fill").foregroundStyle(ink)
                    if parent.components.isEmpty {
                        Text(drive == nil ? "—" : "Top level")
                    } else {
                        Text(parent.components.joined(separator: "  ›  "))
                            .lineLimit(1).truncationMode(.head).help(parent.path)
                            .accessibilityLabel("Save in " + parent.path)
                        Button { parent = .root } label: {
                            Image(systemName: "arrow.uturn.backward.circle").frame(width: 24, height: 26)
                        }.buttonStyle(.plain).foregroundStyle(muted).help("Reset to top level")
                            .accessibilityLabel("Reset destination to top level")
                    }
                    Spacer(minLength: 0)
                    Button("Browse…", action: browse).keyboardShortcut("b").disabled(drive == nil || scanning)
                }.frame(height: 44)
                if createSubfolder {
                    Divider()
                    HStack(spacing: 10) {
                        Text("Name").foregroundStyle(muted).frame(width: 74, alignment: .leading)
                        HStack(spacing: 8) {
                            Image(systemName: "folder.badge.plus").foregroundStyle(ink)
                            TextField("Folder name", text: $folder).textFieldStyle(.plain)
                                .focused($naming).accessibilityLabel("New folder name").help(folder)
                            if !folder.isEmpty {
                                Button { folder = ""; naming = true } label: {
                                    Image(systemName: "xmark.circle.fill").frame(width: 24, height: 26)
                                }.buttonStyle(.plain).foregroundStyle(muted).accessibilityLabel("Clear folder name")
                            }
                        }.padding(.leading, 9).padding(.trailing, 3).frame(height: 30)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(naming ? ink : border, lineWidth: naming ? 2 : 1))
                    }.frame(height: 50)
                }
            }
            .padding(.horizontal, 15).background(panel, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(border))
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if let issue {
                Button { problem = issue } label: {
                    Label(issue, systemImage: "exclamationmark.triangle").lineLimit(2).multilineTextAlignment(.leading)
                }.buttonStyle(.plain).help(issue)
            } else if !sources.isEmpty {
                Text(scan.map(summary) ?? "Calculating size…").foregroundStyle(muted).monospacedDigit()
            }
            Spacer()
            Button { rememberSkip = false; pending = drive } label: {
                HStack(spacing: 9) {
                    Text("Copy to Drive").fontWeight(.semibold)
                    Image(systemName: "arrow.right").fontWeight(.semibold)
                }.frame(minWidth: 132, minHeight: 24)
            }.buttonStyle(.borderedProminent).tint(accent).controlSize(.large)
                .keyboardShortcut(.defaultAction).disabled(!ready)
        }.frame(minHeight: 44)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
            Text(title).font(.callout).foregroundStyle(muted)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title).accessibilityValue(value)
    }

    private func statistics(_ stats: TransferStats, verifying: Bool) -> some View {
        let amount = stats.copied.formatted(.byteCount(style: .file, spellsOutZero: false))
        let total = stats.total.formatted(.byteCount(style: .file, spellsOutZero: false))
        let speed = stats.bytesPerSecond.flatMap { Int64(exactly: $0.rounded()) }.map {
            $0.formatted(.byteCount(style: .file, spellsOutZero: false)) + "/s"
        }
        return HStack(spacing: 6) {
            metric("Copied", "\(amount) / \(total)")
            Divider().frame(height: 28)
            metric(verifying ? "Read speed" : "Write speed", speed ?? "—")
            Divider().frame(height: 28)
            metric("Time left", stats.timeText)
        }
        .padding(.vertical, 13).padding(.horizontal, 8)
        .background(panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(border))
        .help("Time left includes copying and verification.")
    }

    private func activity(_ step: ProgressUpdate) -> some View {
        VStack(spacing: 14) {
            Spacer()
            ZStack {
                Circle().stroke(ink.opacity(0.10), lineWidth: 12)
                if let value = step.fraction, let percent = step.percentText() {
                    Circle().trim(from: 0, to: value)
                        .stroke(AngularGradient(colors: [ink, .mint, ink], center: .center), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(percent).font(.system(size: 34, weight: .semibold, design: .rounded))
                        .monospacedDigit().minimumScaleFactor(0.75).lineLimit(1).padding(18)
                } else { ProgressView().controlSize(.large) }
            }.frame(width: 174, height: 174)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(step.stage).accessibilityValue(step.percentText() ?? "")
            VStack(spacing: 5) {
                Text(step.stage).font(.title2.bold())
                Text(step.name).lineLimit(1).truncationMode(.middle).foregroundStyle(muted).help(step.name)
            }
            if let stats = step.stats, stats.total > 0 {
                statistics(stats, verifying: step.stage == "Verifying")
            }
            Spacer()
            Label(([drive?.name].compactMap { $0 } + outputComponents).joined(separator: "  ›  "),
                  systemImage: "externaldrive.fill").lineLimit(1).truncationMode(.middle)
            Text("Keep the drive connected.").foregroundStyle(muted)
        }.frame(maxWidth: .infinity).padding(.bottom, 16)
    }

    private func completion(_ location: URL) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.hierarchical)
                .font(.system(size: 70)).foregroundStyle(ink)
            Text("Copy complete").font(.title.bold())
            Text(resultText).foregroundStyle(muted)
            if !skippedLinks.isEmpty {
                Button { showReport = true } label: {
                    Label(linkCount(skippedLinks.count) + " skipped · View list", systemImage: "link")
                }.buttonStyle(.link)
            }
            Label(location.pathComponents.dropFirst(2).joined(separator: "  ›  "), systemImage: "folder.fill")
                .lineLimit(2).truncationMode(.middle).padding(.vertical, 12).help(location.path)
            HStack {
                Button("New Transfer") { result = nil; copiedItems = []; skippedLinks = [] }.keyboardShortcut("n")
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(copiedItems) }
                    .buttonStyle(.borderedProminent).tint(accent).keyboardShortcut(.defaultAction)
            }.controlSize(.large)
            Spacer()
        }.frame(maxWidth: .infinity)
    }

    private func browse() {
        guard let target = drive, let mount = target.mount else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a folder on \(target.name)"
        panel.message = createSubfolder
            ? "Choose where to create “\(folder.isEmpty ? "New folder" : folder)” on \(target.name)."
            : "Choose a folder on \(target.name) for your items."
        let validator = FolderPickerDelegate(mount: mount)
        panel.delegate = validator
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.resolvesAliases = false
        panel.directoryURL = parent.url(on: mount)
        guard withExtendedLifetime(validator, { panel.runModal() }) == .OK, let url = panel.url else { return }
        guard selected == target.id, Drive.registryID(target.device) == target.id else {
            problem = "The drive changed. Choose a destination again."
            return
        }
        do { parent = try Destination(selecting: url, on: mount) }
        catch { problem = error.localizedDescription }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func summary(_ scan: SourceScan) -> String {
        guard scan.files > 0 else { return "Folders only" }
        let count = scan.files == 1 ? "1 file" : "\(scan.files) files"
        return "\(count)  ·  \(Self.size(scan.bytes))"
    }

    private func summarize(_ selection: ScanRequest) async {
        guard !Task.isCancelled, request == selection else { return }
        completedRequest = nil
        scanResult = nil
        guard !selection.sources.isEmpty else { return }
        let worker = Task.detached(priority: .utility) {
            try SourceScan(sources: selection.sources)
        }
        let outcome = await withTaskCancellationHandler(operation: { await worker.result }, onCancel: { worker.cancel() })
        guard !Task.isCancelled, request == selection else { return }
        scanResult = outcome
        completedRequest = selection
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.resolvesAliases = false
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

    private func transfer(to target: Drive, scan: SourceScan) {
        guard ready, completedRequest == request, target.id == selected else { problem = "The drive changed. Choose a destination again."; return }
        let name = newFolder, destination = parent
        progress = .init(stage: "Preparing files")
        AppDelegate.transferring = true
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                              reason: "Copying files to NTFS")
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Result { () -> (URL, Int, [String], [String]) in
                let plan = try Plan(scan: scan, folder: name, destination: destination, excluding: target.mount)
                let location = try target.transfer(plan) { step in
                    DispatchQueue.main.async { progress = step }
                }
                return (location, plan.files, plan.topLevelNames, plan.skippedLinks)
            }
            DispatchQueue.main.async {
                ProcessInfo.processInfo.endActivity(activity)
                AppDelegate.transferring = false
                progress = nil
                do {
                    let (location, count, names, links) = try outcome.get()
                    result = location
                    skippedLinks = links
                    copiedItems = name == nil ? names.map {
                        location.appendingPathComponent($0, isDirectory: false)
                    } : [location]
                    resultText = count == 0 ? "Folders copied" : "\(count) \(count == 1 ? "file" : "files") verified"
                    sources.removeAll()
                    folder = defaultFolder()
                } catch { problem = error.localizedDescription; rescanID += 1 }
                refresh()
            }
        }
    }
}
