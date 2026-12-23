// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import IOKit

private func run(_ program: String, _ arguments: [String]) throws -> Data {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw Problem(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return data
}

private func diskInfo(_ args: [String]) throws -> [String:Any] {
    let data = try run("/usr/sbin/diskutil", args)
    guard let result = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String:Any]
    else { throw Problem("Could not read disk information.") }
    return result
}

struct Drive: Identifiable {
    let id: UInt64
    let device: String
    let name: String
    let mount: URL?
    let free: Int64
    var node: String { "/dev/" + device }

    static func registryID(_ device: String) -> UInt64? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, device))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var identifier: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &identifier) == KERN_SUCCESS else { return nil }
        return identifier
    }

    // diskutil normally reports VirtualOrPhysical only for the whole disk.
    // Resolve that disk again on every validation, including after unmount.
    static func isExternalPhysical(_ info: [String: Any],
                                   lookup: (String) throws -> [String: Any]) rethrows -> Bool {
        guard info["Internal"] as? Bool == false else { return false }
        if let kind = info["VirtualOrPhysical"] as? String { return kind == "Physical" }
        guard info["WholeDisk"] as? Bool == false,
              let parent = info["ParentWholeDisk"] as? String,
              parent.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil,
              let child = info["DeviceIdentifier"] as? String, child.hasPrefix(parent + "s")
        else { return false }
        let disk = try lookup(parent)
        return disk["DeviceIdentifier"] as? String == parent &&
            disk["WholeDisk"] as? Bool == true && disk["Internal"] as? Bool == false &&
            disk["VirtualOrPhysical"] as? String == "Physical"
    }

    static func inspect(_ device: String) throws -> Drive? {
        guard device.range(of: #"^disk[0-9]+(s[0-9]+)*$"#, options: .regularExpression) != nil,
              let id = registryID(device) else { return nil }
        let info = try diskInfo(["info", "-plist", device])
        guard info["DeviceIdentifier"] as? String == device,
              info["Internal"] as? Bool == false, info["WritableMedia"] as? Bool == true,
              (info["FilesystemType"] as? String)?.lowercased() == "ntfs" else { return nil }
        #if DEVICE_TEST
        guard info["BusProtocol"] as? String == "Disk Image",
              info["VirtualOrPhysical"] as? String == "Virtual" else { return nil }
        #else
        guard try isExternalPhysical(info, lookup: { try diskInfo(["info", "-plist", $0]) })
        else { return nil }
        #endif
        guard registryID(device) == id else { return nil }
        let path = info["MountPoint"] as? String ?? ""
        let mount = path.isEmpty ? nil : URL(fileURLWithPath: path)
        let label = info["VolumeName"] as? String ?? ""
        return Drive(id: id, device: device, name: label.isEmpty ? mount?.lastPathComponent ?? device : label,
                     mount: mount, free: (info["FreeSpace"] as? NSNumber)?.int64Value ?? 0)
    }

    static func available() throws -> [Drive] {
        let list = try diskInfo(["list", "-plist", "external", "physical"])
        guard let devices = list["AllDisks"] as? [String] else { throw Problem("Could not list drives.") }
        return devices.compactMap { try? inspect($0) }.filter { $0.mount != nil }
    }

    private func openDevice() throws -> Int32 {
        #if !DEVICE_TEST || DIRECT_IMAGE_TEST
        let file = open(node, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        if file >= 0 { return file }
        guard errno == EACCES || errno == EPERM else {
            throw Problem("Cannot open \(device) (\(String(cString: strerror(errno)))).")
        }
        #endif
        // Launch Apple's authorization tool directly from Portage. An elevated
        // AppleScript shell loses the app's removable-volume consent on macOS.
        // Keep the channel private to the two processes, with no socket path.
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
            throw Problem("Could not prepare the macOS disk authorization request.")
        }
        let receiver = pair[0]
        let sender = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        defer { close(receiver) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/libexec/authopen")
        // Numeric O_RDWR only. authopen -w would truncate the target.
        process.arguments = ["-stdoutpipe", "-o", String(O_RDWR), node]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = sender
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        try? sender.close()
        let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            if detail.contains("Operation not permitted") || detail.contains("Permission denied") {
                throw Problem(Self.privacyMessage)
            }
            throw Problem("macOS did not authorize access to \(name). No files were copied. \(detail)")
        }
        let fd = receive_disk(receiver, node)
        guard fd >= 0 else {
            throw Problem("macOS did not return a writable handle for the selected NTFS volume. No files were copied.")
        }
        return fd
    }

    private static let privacyMessage = "Allow Portage to access removable volumes in System Settings → Privacy & Security → Files & Folders, then retry. No files were copied."

    private func confirmed(mounted: Bool) throws -> Drive {
        guard let current = try Drive.inspect(device), current.id == id, (current.mount != nil) == mounted else {
            throw Problem("The selected drive changed or is unavailable. Reconnect it and refresh.")
        }
        return current
    }

    private func write(_ plan: Plan, report: Engine.Report) throws {
        _ = try confirmed(mounted: false)
        report(.init(stage: "Opening drive"))
        let fd = try openDevice()
        defer { close(fd) }
        _ = try confirmed(mounted: false)
        try Engine.copy(plan, to: fd, report: report)
    }

    func transfer(_ plan: Plan, report: Engine.Report) throws -> URL {
        let current = try confirmed(mounted: true)
        guard current.free == 0 || plan.bytes < current.free else { throw Problem("There isn’t enough free space.") }
        guard let mount = current.mount else { throw Problem("The drive is no longer mounted.") }
        // Request the GUI app's removable-volume permission while still mounted.
        guard let directory = opendir(mount.path) else {
            if errno == EPERM || errno == EACCES { throw Problem(Self.privacyMessage) }
            throw Problem("Cannot read \(name). Reconnect the drive and try again.")
        }
        closedir(directory)
        try plan.destination.validate(on: mount)
        let parent = plan.destination.url(on: mount)
        guard !FileManager.default.fileExists(atPath: parent.appendingPathComponent(plan.folder).path)
        else { throw Problem("“\(plan.folder)” already exists. Choose a new folder name.") }
        report(.init(stage: "Unmounting \(name)"))
        do { _ = try run("/usr/sbin/diskutil", ["unmount", device]) }
        catch { throw Problem("Close any open files on \(name) and try again. \(error.localizedDescription)") }

        let result = Result { try write(plan, report: report) }
        report(.init(stage: "Returning drive to Finder"))
        let restored: URL
        do {
            guard Drive.registryID(device) == id else { throw Problem("The drive was disconnected.") }
            _ = try run("/usr/sbin/diskutil", ["mount", "readOnly", device])
            guard let point = try confirmed(mounted: true).mount else { throw Problem("No mount point.") }
            restored = point
        } catch {
            let status: String
            switch result {
            case .success: status = "Files were copied and verified."
            case .failure(let problem): status = problem.localizedDescription
            }
            throw Problem("\(status) Could not remount \(name). Check it in Disk Utility. \(error.localizedDescription)")
        }
        try result.get()
        return plan.destination.url(on: restored).appendingPathComponent(plan.folder, isDirectory: true)
    }
}
