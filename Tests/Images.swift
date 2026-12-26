import Foundation
import CryptoKit

func expectFailure(_ detail: String, _ operation: () throws -> Void) {
    do {
        try operation()
        fatalError("Expected failure: \(detail)")
    } catch {
        precondition(error.localizedDescription.contains(detail), error.localizedDescription)
    }
}

private func testDiskClassification() {
    let child: [String: Any] = ["DeviceIdentifier": "disk8s2", "ParentWholeDisk": "disk8",
                                "Internal": false, "WholeDisk": false]
    let parent: [String: Any] = ["DeviceIdentifier": "disk8", "VirtualOrPhysical": "Physical",
                                 "Internal": false, "WholeDisk": true]
    precondition(Drive.isExternalPhysical(child) { $0 == "disk8" ? parent : [:] })
    precondition(Drive.isExternalPhysical(parent) { _ in fatalError("Unexpected parent lookup") })
    for (key, value) in ["VirtualOrPhysical": "Virtual", "Internal": true,
                         "WholeDisk": false, "DeviceIdentifier": "disk9"] as [String: Any] {
        var invalid = parent
        invalid[key] = value
        precondition(!Drive.isExternalPhysical(child) { _ in invalid })
    }
    precondition(!Drive.isExternalPhysical(child) { _ in [:] })
    var virtual = child
    virtual["VirtualOrPhysical"] = "Virtual"
    precondition(!Drive.isExternalPhysical(virtual) { _ in parent })
    print("Passed external partition, whole disk and excluded device checks.")
}

private func testTransferStats() {
    var write = PassMeter(total: 1_000, writing: true, start: 20)
    let start = write.sample(bytes: 0, at: 20)
    precondition(start.secondsLeft == nil && start.bytesPerSecond == nil)
    let first = write.sample(bytes: 100, at: 21)
    precondition(first.copied == 100 && first.bytesPerSecond == 100)
    precondition(first.secondsLeft == 19) // 900 to copy + 1,000 to verify
    let burst = write.sample(bytes: 500, at: 22)
    precondition(burst.bytesPerSecond! > 100 && burst.bytesPerSecond! < 400)
    var read = PassMeter(total: 1_000, writing: false, start: 50)
    precondition(read.sample(bytes: 0, at: 50).bytesPerSecond == nil)
    let verifying = read.sample(bytes: 250, at: 51)
    precondition(verifying.copied == 1_000 && verifying.bytesPerSecond == 250)
    precondition(verifying.secondsLeft == 3)
    var empty = PassMeter(total: 0, writing: true, start: 0)
    precondition(empty.sample(bytes: 0, at: 1).secondsLeft == nil)
    for (seconds, label) in [(0.3, "<1s"), (59.9, "1m 0s"), (3612, "1h 0m"), (90000, "1d 1h")] {
        precondition(TransferStats(copied: 0, total: 1, bytesPerSecond: nil, secondsLeft: seconds).timeText == label)
    }
    print("Passed throughput, smoothing, verification and ETA checks.")
}

@main struct Images {
    static func main() throws {
        testDiskClassification()
        testTransferStats()
        for (fraction, expected) in [(0.0, "0.00%"), (0.5, "50.00%"), (0.12341, "12.34%"),
                                     (0.999999, "99.99%"), (1.0, "100.00%")] {
            let step = ProgressUpdate(stage: "Testing", fraction: fraction)
            precondition(step.percentText(locale: Locale(identifier: "en_US")) == expected)
        }
        let base = URL(fileURLWithPath: CommandLine.arguments[1])
        let image = base.appendingPathComponent("disk.img")
        let fd = open(image.path, O_RDWR | O_NOFOLLOW)
        guard fd >= 0 else { fatalError("Missing fixture") }
        defer { close(fd) }
        let initial = UInt16(CommandLine.arguments[2])!
        func assertFlags(_ expected: UInt16) {
            let handle = volume_open(fd, 0)!
            precondition(volume_flags(handle) == expected)
            precondition(volume_close(handle) == 0)
        }
        assertFlags(initial)
        let tree = base.appendingPathComponent("Tree")
        let leaf = tree.appendingPathComponent("Nested")
        let link = base.appendingPathComponent("link")
        let file = leaf.appendingPathComponent("résumé 🎒.txt")
        let fm = FileManager.default
        try fm.createDirectory(at: leaf.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        try Data("Hello from Portage".utf8).write(to: file)
        try Data().write(to: tree.appendingPathComponent("zero"))
        try Data((0..<(5 * 1024 * 1024 + 17)).map { UInt8(truncatingIfNeeded: $0) })
            .write(to: tree.appendingPathComponent("multi.bin"))
        for i in 0..<240 {
            try Data("sample \(i)".utf8).write(to: leaf.appendingPathComponent("item-\(i).txt"))
        }
        try fm.createSymbolicLink(at: link, withDestinationURL: tree)
        for bad in ["../escape", ":", "a|b", ".", "con.txt", "AUX", "lpt2", "trail ", "trail.", ""] {
            expectFailure("Windows-compatible") { try Plan.validate(bad) }
        }
        for folder: String? in [nil, "Copy"] {
            expectFailure("Only symbolic links") { _ = try Plan(sources: [link], folder: folder) }
        }
        let fifo = base.appendingPathComponent("pipe")
        precondition(mkfifo(fifo.path, 0o600) == 0)
        expectFailure("special file") { _ = try Plan(sources: [file, fifo], folder: nil) }
        expectFailure("share a destination") { _ = try Plan(sources: [file, file], folder: "Copy") }
        expectFailure("destination drive") { _ = try Plan(sources: [file], folder: "Copy", excluding: tree) }

        let picked = try Destination(selecting: leaf, on: tree)
        precondition(picked.path == "/Nested")
        let root = try Destination(selecting: tree, on: tree)
        precondition(root == .root)
        expectFailure("Choose a folder on") { _ = try Destination(selecting: base, on: tree) }
        expectFailure("Links") { _ = try Destination(selecting: link, on: base) }
        expectFailure("Windows-compatible") { _ = try Destination([".."]) }
        expectFailure("system folders") { _ = try Destination(["$RECYCLE.BIN"]) }

        // One directory enumeration feeds both modes and the final mount check.
        let scan = try SourceScan(sources: [tree, link])
        let plan = try Plan(scan: scan, folder: "First Copy")
        let target = try Destination(["Photos", "Trips"])
        let rebased = try Plan(scan: scan, folder: nil, destination: target)
        precondition(rebased.entries.first?.path == "/Photos/Trips/Tree")
        precondition(rebased.entries.contains { $0.path == "/Photos/Trips/Tree/Nested/Empty" })
        precondition(rebased.topLevelNames == ["Tree"] && plan.topLevelNames == ["First Copy"])
        precondition(scan.files == plan.files && scan.bytes == rebased.bytes && scan.skippedLinks == [link.path])
        expectFailure("destination drive") { _ = try Plan(scan: scan, folder: nil, excluding: tree) }
        precondition(plan.files == 243)
        var stages = [String]()
        var copied: Int64 = 0
        try Engine.copy(plan, to: fd) { step in
            stages.append(step.stage)
            if step.stage == "Copying" || step.stage == "Verifying" {
                guard let stats = step.stats else { fatalError("Missing transfer statistics") }
                precondition(stats.total == plan.bytes && stats.copied >= copied && stats.copied <= plan.bytes)
                if step.stage == "Verifying" { precondition(copied == plan.bytes) }
                copied = stats.copied
            }
        }
        precondition(stages.contains("Copying") && stages.contains("Verifying") && stages.last == "Verified")
        func fingerprint() throws -> SHA256.Digest { try SHA256.hash(data: Data(contentsOf: image)) }
        func unchanged(_ detail: String, _ operation: () throws -> Void) throws {
            let before = try fingerprint()
            expectFailure(detail, operation)
            let after = try fingerprint()
            precondition(before == after, "Rejected operation changed disk")
        }
        let scratch = base.appendingPathComponent("Mutable")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        let mutable = scratch.appendingPathComponent("sample")
        try Data("one".utf8).write(to: mutable)
        func rejectStale(_ selection: URL, mutate: () throws -> Void) throws {
            let cached = try SourceScan(sources: [selection])
            try mutate()
            try unchanged("changed") {
                try Engine.copy(Plan(scan: cached, folder: "Stale"), to: fd) { _ in }
            }
        }
        try rejectStale(mutable) { try Data("longer".utf8).write(to: mutable) }
        try rejectStale(scratch) { try Data().write(to: scratch.appendingPathComponent("added")) }
        try rejectStale(mutable) {
            try fm.removeItem(at: mutable)
            try fm.createSymbolicLink(at: mutable, withDestinationURL: file)
        }
        try rejectStale(scratch) {
            try fm.removeItem(at: mutable)
            try Data().write(to: mutable)
        }
        print("Passed scan reuse, destination binding and stale source checks.")
        try unchanged("already exists") {
            try Engine.copy(Plan(sources: [file], folder: "first COPY"), to: fd) { _ in }
        }
        let subfolder = try Destination(["First Copy", "Tree", "Nested"])
        let nested = try Plan(sources: [file], folder: "Travel 2026", destination: subfolder)
        precondition(nested.entries[0].path == "/First Copy/Tree/Nested/Travel 2026")
        try Engine.copy(nested, to: fd) { _ in }
        try unchanged("already exists") { try Engine.copy(nested, to: fd) { _ in } }
        let album = base.appendingPathComponent("Album")
        try fm.createDirectory(at: album, withIntermediateDirectories: false)
        try Data("photo".utf8).write(to: album.appendingPathComponent("photo.txt"))
        let binary = tree.appendingPathComponent("multi.bin")
        let duplicate = base.appendingPathComponent("ITEM-210.TXT")
        try Data("replacement".utf8).write(to: duplicate)
        for conflict in [file, duplicate, leaf.appendingPathComponent("Empty")] {
            try unchanged("“\(conflict.lastPathComponent)” already exists") {
                let batch = try Plan(sources: [binary, album, conflict], folder: nil, destination: subfolder)
                try Engine.copy(batch, to: fd) { _ in }
            }
        }
        let direct = try Plan(sources: [binary, album], folder: nil, destination: subfolder)
        precondition(direct.entries.map(\.path) == ["multi.bin", "Album", "Album/photo.txt"].map { subfolder.path + "/" + $0 })
        precondition(direct.outputURL(on: base) == subfolder.url(on: base))
        try Engine.copy(direct, to: fd) { _ in }
        let top = try Plan(sources: [file], folder: nil)
        precondition(top.outputURL(on: base) == base)
        try Engine.copy(top, to: fd) { _ in }
        try unchanged("already exists") { try Engine.copy(top, to: fd) { _ in } }
        expectFailure("Windows-compatible") { _ = try Plan(sources: [file], folder: "") }
        print("Passed direct file, folder, top level and late collision checks.")
        for invalid in [["Missing"], ["First Copy", "Tree", "zero"]] {
            try unchanged("destination") {
                try Engine.copy(Plan(sources: [file], folder: "Stop", destination: Destination(invalid)), to: fd) { _ in }
            }
        }
        print("Passed nested folder, selection boundary and unchanged-disk checks.")
        let env = base.appendingPathComponent(".venv")
        let bin = env.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("activate".utf8).write(to: bin.appendingPathComponent("activate"))
        var skipped = [link.path]
        for (name, target) in [("python", file.path), ("cycle", ".."), ("bad?", "missing"), ("alias", "activate")] {
            let path = bin.appendingPathComponent(name).path
            try fm.createSymbolicLink(atPath: path, withDestinationPath: target)
            skipped.append(path)
        }
        for folder: String? in [nil, "Project"] {
            let mixed = try Plan(sources: [env, link], folder: folder, excluding: tree)
            precondition(mixed.skippedLinks == skipped.sorted())
            precondition(mixed.topLevelNames == [folder ?? ".venv"])
            precondition(mixed.files == 1 && mixed.bytes == 8)
            precondition(mixed.entries.map(\.name) == [folder].compactMap { $0 } + [".venv", "bin", "activate"])
            try Engine.copy(mixed, to: fd) { _ in }
        }
        print("Passed mixed, cyclic, dangling, external and links-only selection checks.")
        let huge = base.appendingPathComponent("huge")
        try Data().write(to: huge)
        guard truncate(huge.path, 200 * 1024 * 1024) == 0 else { fatalError("truncate") }
        try unchanged("free space") {
            try Engine.copy(Plan(sources: [huge], folder: "Too big"), to: fd) { _ in }
        }
        let changed = try Plan(sources: [file], folder: "Changed")
        try Data("Changed".utf8).write(to: file)
        expectFailure("changed") { try Engine.copy(changed, to: fd) { _ in } }
        let second = try Plan(sources: [file], folder: "Second")
        try Engine.copy(second, to: fd) { _ in }
        // Simulate a dirty volume, then restore only this disposable image.
        assertFlags(initial)
        let v = volume_open(fd, 1)!
        precondition(volume_mark(v, 1) == 0 && volume_close(v) == 0)
        assertFlags(initial | 1)
        try unchanged("dirty") {
            try Engine.copy(Plan(sources: [file], folder: "Dirty"), to: fd) { _ in }
        }
        let cleanup = volume_open(fd, 1)!
        precondition(volume_mark(cleanup, 0) == 0 && volume_close(cleanup) == 0)
        assertFlags(initial)
        print(String(format: "Verified flags 0x%04X survive writes and dirty-bit changes.", Int(initial)))
        print("Passed content, validation, interrupted source, duplicate, space and dirty-volume tests.")
    }
}
