// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// Keep a compact identity for each directory entry, including skipped links.
// A directory's change time also catches additions after enumeration.
struct SourceStamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let kind: mode_t
    let size: Int64
    let modified, changed: Int
    let modifiedNS, changedNS: Int

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        kind = info.st_mode & S_IFMT
        size = info.st_size
        modified = info.st_mtimespec.tv_sec
        changed = info.st_ctimespec.tv_sec
        modifiedNS = info.st_mtimespec.tv_nsec
        changedNS = info.st_ctimespec.tv_nsec
    }

    static func read(_ url: URL) throws -> SourceStamp {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw Problem("Cannot inspect “\(url.path)” (\(String(cString: strerror(errno)))).")
        }
        return SourceStamp(info)
    }
}

struct SourceScan {
    struct Item {
        let url: URL
        let parent: String
        let name: String
        let stamp: SourceStamp
    }

    private(set) var items = [Item]()
    private(set) var bytes: Int64 = 0
    private(set) var files = 0
    private(set) var topLevelNames = [String]()
    private(set) var skippedLinks = [String]()

    init(sources: [URL]) throws {
        guard !sources.isEmpty else { throw Problem("Add files or folders first.") }
        try append(sources, parent: "")
        guard !topLevelNames.isEmpty else {
            throw Problem("Only symbolic links selected. Add a regular file or folder to copy.")
        }
        skippedLinks.sort()
    }

    private mutating func append(_ urls: [URL], parent: String) throws {
        var seen = Set<String>()
        for url in urls {
            try Task.checkCancellation()
            let stamp = try SourceStamp.read(url)
            let name = url.lastPathComponent.precomposedStringWithCanonicalMapping
            items.append(Item(url: url, parent: parent, name: name, stamp: stamp))
            if stamp.kind == S_IFLNK {
                skippedLinks.append(url.path)
                continue
            }
            try Plan.validate(name)
            guard seen.insert(name.uppercased()).inserted else {
                throw Problem("Two items named “\(name)” would share a destination. Rename one first.")
            }
            if parent.isEmpty { topLevelNames.append(name) }
            switch stamp.kind {
            case S_IFDIR:
                let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                try append(children, parent: parent + "/" + name)
            case S_IFREG:
                guard FileManager.default.isReadableFile(atPath: url.path) else {
                    throw Problem("Cannot read “\(url.path)”. Check file permissions.")
                }
                guard stamp.size >= 0, stamp.size < Int64.max - bytes else { throw Problem("Selection is too large.") }
                bytes += stamp.size
                files += 1
            default:
                throw Problem("“\(url.path)” is a special file. Choose regular files and folders.")
            }
        }
    }
}

struct Entry {
    let source: URL?
    let parent: String
    let name: String
    let size: Int64
    let stamp: SourceStamp?
    var directory: Bool { source == nil }
    var path: String { parent == "/" ? "/" + name : parent + "/" + name }
}

struct Plan {
    private(set) var entries = [Entry]()
    private(set) var bytes: Int64 = 0
    private(set) var files = 0
    let destination: Destination
    let folder: String?
    private(set) var topLevelNames = [String]()
    private(set) var skippedLinks = [String]()

    func outputURL(on mount: URL) -> URL {
        let parent = destination.url(on: mount)
        return folder.map { parent.appendingPathComponent($0, isDirectory: true) } ?? parent
    }

    static func validate(_ name: String) throws {
        let forbidden = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)
        let base = name.components(separatedBy: ".")[0].trimmingCharacters(in: .whitespaces).uppercased()
        guard !name.isEmpty, name.utf16.count <= 255, !name.hasSuffix("."), !name.hasSuffix(" "),
              name.rangeOfCharacter(from: forbidden) == nil,
              base.range(of: #"^(CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|COM[1-9¹²³]|LPT[1-9¹²³])$"#,
                         options: .regularExpression) == nil else {
            throw Problem("Choose a Windows-compatible name for “\(name)”.")
        }
    }

    init(sources: [URL], folder: String?, destination: Destination = .root, excluding mount: URL? = nil) throws {
        try self.init(scan: SourceScan(sources: sources), folder: folder, destination: destination, excluding: mount)
    }

    // Bind the scan to the final destination without enumerating directories again.
    init(scan: SourceScan, folder: String?, destination: Destination = .root, excluding mount: URL? = nil) throws {
        self.destination = destination
        self.folder = folder?.precomposedStringWithCanonicalMapping
        bytes = scan.bytes
        files = scan.files
        skippedLinks = scan.skippedLinks
        topLevelNames = self.folder.map { [$0] } ?? scan.topLevelNames
        var base = destination.path
        if let name = self.folder {
            try Self.validate(name)
            let root = Entry(source: nil, parent: base, name: name, size: 0, stamp: nil)
            entries.append(root)
            base = root.path
        }
        let prefix = base == "/" ? "" : base
        // A mounted external volume has its own device ID. Check every item,
        // including nested mounts, without resolving every path component again.
        let excluded = mount?.resolvingSymlinksInPath()
        let excludedDevice: dev_t?
        if let excluded {
            let volume = try SourceStamp.read(excluded)
            let parent = try SourceStamp.read(excluded.deletingLastPathComponent())
            excludedDevice = volume.device == parent.device ? nil : volume.device
        } else {
            excludedDevice = nil
        }
        for item in scan.items {
            try Task.checkCancellation()
            let url = item.url
            guard try SourceStamp.read(url) == item.stamp else {
                throw Problem("“\(item.name)” changed. Review the updated selection and try again.")
            }
            if item.stamp.kind == S_IFLNK { continue }
            if let excluded {
                let onDestination: Bool
                if let excludedDevice {
                    onDestination = item.stamp.device == excludedDevice
                } else {
                    let path = url.resolvingSymlinksInPath().path
                    onDestination = path == excluded.path || path.hasPrefix(excluded.path + "/")
                }
                if onDestination {
                    throw Problem("Remove “\(item.name)” from the queue. It is on the destination drive.")
                }
            }
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                throw Problem("Cannot read “\(url.path)”. Check file permissions.")
            }
            let file = item.stamp.kind == S_IFREG
            let entry = Entry(source: file ? url : nil, parent: item.parent.isEmpty ? base : prefix + item.parent,
                              name: item.name, size: file ? item.stamp.size : 0, stamp: item.stamp)
            guard entry.path.utf16.count < 32000 else { throw Problem("Destination path is too long.") }
            entries.append(entry)
        }
    }
}

struct TransferStats {
    let copied: Int64
    let total: Int64
    let bytesPerSecond: Double?
    let secondsLeft: Double?

    var timeText: String {
        guard let secondsLeft, secondsLeft.isFinite, secondsLeft >= 0 else { return "Estimating…" }
        if secondsLeft < 1 { return "<1s" }
        if secondsLeft > 86400 * 365 { return ">365d" }
        let seconds = Int(ceil(secondsLeft))
        if seconds >= 86400 { return "\(seconds / 86400)d \(seconds / 3600 % 24)h" }
        if seconds >= 3600 { return "\(seconds / 3600)h \(seconds / 60 % 60)m" }
        if seconds >= 60 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds)s"
    }
}

// Each pass has its own byte counter and monotonic clock. Item weights used
// for progress through empty folders never contribute to throughput.
struct PassMeter {
    let total: Int64
    let writing: Bool
    private var sampledAt: TimeInterval
    private var sampledBytes: Int64 = 0
    private var rate: Double?

    init(total: Int64, writing: Bool, start: TimeInterval) {
        self.total = total
        self.writing = writing
        sampledAt = start
    }

    mutating func sample(bytes: Int64, at now: TimeInterval) -> TransferStats {
        let elapsed = now - sampledAt
        if elapsed >= 0.5 {
            let current = Double(bytes - sampledBytes) / elapsed
            // Smooth bursts with a three-second time constant.
            if let previous = rate, previous > 0 {
                rate = current + (previous - current) * exp(-elapsed / 3)
            } else if current > 0 {
                rate = current
            }
            sampledAt = now
            sampledBytes = bytes
        }
        // Use write speed as a proxy for the pending read-back until it starts.
        let remaining = Double(total - bytes) + (writing ? Double(total) : 0)
        let eta = rate.flatMap { $0 > 0 ? remaining / $0 : nil }
        return TransferStats(copied: writing ? bytes : total, total: total,
                             bytesPerSecond: rate, secondsLeft: eta)
    }
}

struct ProgressUpdate {
    let stage: String
    var name = ""
    var fraction: Double? = nil
    var stats: TransferStats?

    func percentText(locale: Locale = .current) -> String? {
        guard let fraction else { return nil }
        // Do not display 100.00% until verification has finished.
        let value = fraction < 1 ? min(fraction, 0.9999) : 1
        return value.formatted(.percent.precision(.fractionLength(2)).locale(locale))
    }
}

enum Engine {
    typealias Report = (ProgressUpdate) -> Void

    private static func withVolume(_ fd: Int32, writing: Bool, _ body: (OpaquePointer) throws -> Void) throws {
        guard let volume = volume_open(fd, writing ? 1 : 0) else {
            let detail = String(cString: strerror(errno))
            throw Problem("NTFS could not open the volume (\(detail)). Check it in Windows and shut Windows down fully.")
        }
        do { try body(volume) }
        catch {
            if volume_close(volume) != 0 { throw Problem("NTFS could not flush the volume. Check it in Windows.") }
            throw error
        }
        if volume_close(volume) != 0 { throw Problem("Could not flush NTFS changes. Check the drive in Windows.") }
    }

    static func copy(_ plan: Plan, to fd: Int32, report: Report) throws {
        report(.init(stage: "Checking NTFS"))
        try withVolume(fd, writing: false) { v in
            guard volume_check(v, plan.destination.path, plan.bytes, Int64(plan.entries.count)) == 0 else {
                switch errno {
                case ENOTDIR, ENOENT, ELOOP, EACCES:
                    throw Problem("The destination is missing or protected. Choose a regular folder on the drive.")
                case ENOSPC: throw Problem("There isn’t enough free space for these files and NTFS metadata.")
                case EBUSY:
                    let flags = volume_flags(v)
                    if flags & 1 != 0 {
                        throw Problem("NTFS marks this volume as dirty. Check it in Windows before copying. No files were written.")
                    }
                    throw Problem(String(format: "Portage cannot write with NTFS volume flags 0x%04X. No files were written.", Int(flags)))
                case ENOTSUP: throw Problem("Portage supports NTFS version 3.x only.")
                case EPERM: throw Problem("Portage could not rule out Windows hibernation. Shut Windows down fully before copying.")
                default: throw Problem("Could not check NTFS free space or the destination folder (\(String(cString: strerror(errno)))).")
                }
            }
            // Only these names enter an existing directory. All children are
            // created inside brand-new directories, never merged.
            for name in plan.topLevelNames where volume_check_name(v, name) != 0 {
                switch errno {
                case EEXIST: throw Problem(DestinationCheck.conflict(name))
                case EINVAL: throw Problem("Choose a Windows-compatible name for “\(name)”.")
                default: throw Problem("Could not check “\(name)” on the drive (\(String(cString: strerror(errno)))).")
                }
            }
        }
        var hashes = [SHA256.Digest]()
        var inputError: Error?
        var buffer = Data(count: 1024 * 1024)
        let total = Double(plan.bytes) + Double(plan.entries.count)
        var done = 0.0

        func pass(_ v: OpaquePointer, writing: Bool) throws {
            var meter = PassMeter(total: plan.bytes, writing: writing, start: ProcessInfo.processInfo.systemUptime)
            var bytes: Int64 = 0
            var last = -Double.infinity
            func update(_ name: String, force: Bool = false) {
                let now = ProcessInfo.processInfo.systemUptime
                guard force || now - last >= 0.1 else { return }
                last = now
                let stats = meter.sample(bytes: bytes, at: now)
                report(.init(stage: writing ? "Copying" : "Verifying", name: name,
                             fraction: done / (2 * total), stats: stats))
            }
            for (index, item) in plan.entries.enumerated() {
                update(item.name)
                var input: FileHandle?
                if writing, let source = item.source {
                    do {
                        guard try SourceStamp.read(source) == item.stamp else {
                            throw Problem("“\(item.name)” changed. Wait for edits to finish and try again.")
                        }
                        let file = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                        guard file >= 0 else { throw Problem("Cannot open “\(item.name)” for reading.") }
                        var info = stat()
                        guard fstat(file, &info) == 0, SourceStamp(info) == item.stamp else {
                            close(file)
                            throw Problem("“\(item.name)” changed before copying.")
                        }
                        input = FileHandle(fileDescriptor: file, closeOnDealloc: true)
                    } catch { inputError = error; return }
                }
                defer { try? input?.close() }
                guard item_open(v, item.parent, item.name, item.directory ? 1 : 0, item.size) == 0 else {
                    throw Problem("Could not \(writing ? "create" : "verify") “\(item.path)” (\(String(cString: strerror(errno)))).")
                }
                var hash = SHA256()
                var remaining = item.size
                while remaining > 0 {
                    let amount = min(Int(remaining), 1024 * 1024)
                    if let input {
                        do {
                            guard let data = try input.read(upToCount: amount), !data.isEmpty else {
                                throw Problem("“\(item.name)” ended unexpectedly.")
                            }
                            buffer = data
                        } catch { inputError = error; break }
                    } else if buffer.count != amount {
                        buffer.count = amount
                    }
                    let result = buffer.withUnsafeMutableBytes { item_io(v, $0.baseAddress, Int32($0.count)) }
                    guard result == 0 else { throw Problem("NTFS I/O failed for “\(item.name)”. Check the drive in Windows.") }
                    hash.update(data: buffer)
                    remaining -= Int64(buffer.count)
                    done += Double(buffer.count)
                    bytes += Int64(buffer.count)
                    update(item.name)
                }
                guard item_close(v) == 0 else { throw Problem("Could not finish “\(item.name)”. Check the drive in Windows.") }
                if inputError != nil { return }
                if writing, let source = item.source {
                    guard (try? SourceStamp.read(source)) == item.stamp else {
                        inputError = Problem("“\(item.name)” changed during the copy.")
                        return
                    }
                }
                if writing {
                    hashes.append(hash.finalize())
                } else if hash.finalize() != hashes[index] {
                    throw Problem("Verification failed for “\(item.path)”. Keep your original and check the drive.")
                }
                done += 1
                if writing && index == plan.entries.count - 1 { update(item.name, force: true) }
            }
        }

        try withVolume(fd, writing: true) { v in
            guard volume_mark(v, 1) == 0 else { throw Problem("Cannot mark the start of the NTFS write.") }
            try pass(v, writing: true)
        }
        // Only clear our marker after a successful filesystem flush and close.
        try withVolume(fd, writing: true) { v in
            guard volume_mark(v, 0) == 0 else { throw Problem("Cannot mark NTFS clean. Check the drive in Windows.") }
        }
        if let inputError { throw Problem("\(inputError.localizedDescription) The destination may contain partial copies.") }
        try withVolume(fd, writing: false) { try pass($0, writing: false) }
        report(.init(stage: "Verified", fraction: 1))
    }
}
