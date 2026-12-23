// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

struct DestinationCheck: Equatable {
    let directory: URL
    let names: [String]

    func firstConflict() throws -> String? {
        for name in names {
            try Task.checkCancellation()
            var info = stat()
            if lstat(directory.appendingPathComponent(name, isDirectory: false).path, &info) == 0 {
                return Self.conflict(name)
            }
        }
        return nil
    }

    static func conflict(_ name: String) -> String {
        "“\(name)” already exists. Rename it or choose another destination."
    }
}

/// Only volume-relative components survive the unmount. Never pass a macOS
/// filesystem path to the NTFS writer.
struct Destination: Equatable {
    let components: [String]
    static let root = Destination()
    private init() { components = [] }

    init(_ components: [String]) throws {
        for part in components { try Plan.validate(part) }
        if let first = components.first,
           ["SYSTEM VOLUME INFORMATION", "$RECYCLE.BIN", ".TRASHES", ".FSEVENTSD", ".SPOTLIGHT-V100"].contains(first.uppercased()) {
            throw Problem("Choose a folder outside the drive’s system folders.")
        }
        self.components = components.map { $0.precomposedStringWithCanonicalMapping }
    }

    var path: String { "/" + components.joined(separator: "/") }

    func url(on mount: URL) -> URL {
        components.reduce(mount) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    init(selecting url: URL, on mount: URL) throws {
        let root = mount.standardizedFileURL
        let selected = url.standardizedFileURL
        guard url.isFileURL, selected.pathComponents.starts(with: root.pathComponents) else {
            throw Problem("Choose a folder on “\(mount.lastPathComponent)”.")
        }
        try self.init(Array(selected.pathComponents.dropFirst(root.pathComponents.count)))
        try validate(on: root)
    }

    func validate(on mount: URL) throws {
        var cursor = mount
        var rootStat = stat()
        guard lstat(mount.path, &rootStat) == 0 else { throw Problem("Reconnect the drive and choose a folder.") }
        for component in components {
            cursor.appendPathComponent(component, isDirectory: true)
            var info = stat()
            guard lstat(cursor.path, &info) == 0, info.st_dev == rootStat.st_dev,
                  info.st_mode & S_IFMT == S_IFDIR else {
                throw Problem("Choose an existing folder on the selected drive. Links and other volumes aren’t supported.")
            }
        }
    }
}
