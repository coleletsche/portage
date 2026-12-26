// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Entry {
    let source: URL?
    let parent: String
    let name: String
    let size: Int64
    let modified: Date?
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

    // nil copies the selected items directly. An empty name is still invalid.
    init(sources: [URL], folder: String?, destination: Destination = .root, excluding mount: URL? = nil) throws {
        self.destination = destination
        self.folder = folder?.precomposedStringWithCanonicalMapping
        guard !sources.isEmpty else { throw Problem("Add files or folders first.") }
        var parent = destination.path
        if let name = self.folder {
            try Self.validate(name)
            let root = Entry(source: nil, parent: parent, name: name, size: 0, modified: nil)
            guard root.path.utf16.count < 32000 else { throw Problem("Destination path is too long.") }
            entries.append(root)
            parent = root.path
        }
        let initialCount = entries.count
        try append(sources, to: parent, excluding: mount?.resolvingSymlinksInPath().path)
        guard entries.count > initialCount else {
            throw Problem("Only symbolic links selected. Add a regular file or folder to copy.")
        }
        let directory = destination.path
        topLevelNames = entries.lazy.filter { $0.parent == directory }.map(\.name)
        skippedLinks.sort()
    }

    private mutating func append(_ urls: [URL], to parent: String, excluding mount: String?) throws {
        var seen = Set<String>()
        for url in urls {
            try Task.checkCancellation()
            // Inspect the directory entry before resolving paths or validating
            // NTFS names. A link can be dangling, cyclic or outside the selection.
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            if attrs[.type] as? FileAttributeType == .typeSymbolicLink {
                skippedLinks.append(url.path)
                continue
            }
            let name = url.lastPathComponent.precomposedStringWithCanonicalMapping
            try Self.validate(name)
            guard seen.insert(name.uppercased()).inserted else {
                throw Problem("Two items named “\(name)” would share a destination. Rename one first.")
            }
            let path = url.resolvingSymlinksInPath().path
            if let mount, path == mount || path.hasPrefix(mount + "/") {
                throw Problem("Remove “\(name)” from the queue. It is on the destination drive.")
            }
            switch attrs[.type] as? FileAttributeType {
            case .typeDirectory:
                let dir = Entry(source: nil, parent: parent, name: name, size: 0, modified: nil)
                guard dir.path.utf16.count < 32000 else { throw Problem("Folder path is too long.") }
                entries.append(dir)
                let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                try append(children, to: dir.path, excluding: mount)
            case .typeRegular:
                guard let size = (attrs[.size] as? NSNumber)?.int64Value,
                      FileManager.default.isReadableFile(atPath: url.path) else {
                    throw Problem("Cannot read “\(url.path)”. Check file permissions.")
                }
                guard size >= 0, size < Int64.max - bytes else { throw Problem("Selection is too large.") }
                entries.append(Entry(source: url, parent: parent, name: name, size: size,
                                     modified: attrs[.modificationDate] as? Date))
                bytes += size
                files += 1
            default:
                throw Problem("“\(url.path)” is a special file. Choose regular files and folders.")
            }
        }
    }
}

struct ProgressUpdate {
    let stage: String
    var name = ""
    var fraction: Double? = nil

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
        var last = Date.distantPast
        let total = Double(plan.bytes) + Double(plan.entries.count)
        var done = 0.0

        func update(_ writing: Bool, _ name: String) {
            if Date().timeIntervalSince(last) > 0.08 {
                last = Date()
                report(.init(stage: writing ? "Copying" : "Verifying", name: name, fraction: done / (2 * total)))
            }
        }

        func pass(_ v: OpaquePointer, writing: Bool) throws {
            last = .distantPast
            for (index, item) in plan.entries.enumerated() {
                update(writing, item.name)
                var input: FileHandle?
                if writing, let source = item.source {
                    do {
                        let attrs = try FileManager.default.attributesOfItem(atPath: source.path)
                        guard attrs[.type] as? FileAttributeType == .typeRegular,
                              attrs[.modificationDate] as? Date == item.modified,
                              (attrs[.size] as? NSNumber)?.int64Value == item.size else {
                            throw Problem("“\(item.name)” changed. Wait for edits to finish and try again.")
                        }
                        let file = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                        guard file >= 0 else { throw Problem("Cannot open “\(item.name)” for reading.") }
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
                    update(writing, item.name)
                }
                guard item_close(v) == 0 else { throw Problem("Could not finish “\(item.name)”. Check the drive in Windows.") }
                if inputError != nil { return }
                if writing, let source = item.source {
                    let attrs = try? FileManager.default.attributesOfItem(atPath: source.path)
                    guard attrs?[.modificationDate] as? Date == item.modified,
                          (attrs?[.size] as? NSNumber)?.int64Value == item.size else {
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
