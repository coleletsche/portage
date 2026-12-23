// Build only with -DDEVICE_TEST. Accepts a mounted virtual NTFS test image.
#if !DEVICE_TEST
#error("Device tests must be built with physical disks excluded.")
#endif
import Foundation

@main struct DeviceTest {
    static func main() {
        do {
            let args = CommandLine.arguments
            guard args.count == 3, let drive = try Drive.inspect(args[1]),
                  let mount = drive.mount, mount.path == args[2] else {
                throw Problem("Expected the device ID and mount point of a mounted NTFS test image.")
            }
            let archive = URL(fileURLWithPath: "vendor/ntfs-3g.tgz")
            let name = "Test " + UUID().uuidString
            let initial = try Plan(sources: [archive], folder: name)
            let parent = try drive.transfer(initial) { print($0.stage) }
            guard let current = try Drive.inspect(drive.device), let point = current.mount,
                  current.id == drive.id else { throw Problem("Test image changed during remount.") }
            let selected = try Destination(selecting: parent, on: point)
            let plan = try Plan(sources: [archive], folder: "Photos 2026", destination: selected)
            let url = try current.transfer(plan) { print($0.stage) }
            precondition(url.path.hasSuffix("/" + name + "/Photos 2026"))
            print("Verified nested Finder location", url.path)
            let copy = try Data(contentsOf: url.appendingPathComponent(archive.lastPathComponent))
            let original = try Data(contentsOf: archive)
            precondition(copy == original)
            let readme = URL(fileURLWithPath: "README.md")
            let blocked = try Plan(sources: [readme, archive], folder: nil, destination: selected)
            do {
                _ = try current.transfer(blocked) { _ in fatalError("Conflict should stop before unmount") }
                fatalError("Duplicate accepted")
            } catch where error.localizedDescription.contains("already exists") {
                print("Rejected duplicate while mounted.")
            }
            let direct = try Plan(sources: [readme], folder: nil, destination: selected)
            let location = try current.transfer(direct) { print($0.stage) }
            precondition(location.path.hasSuffix("/" + name))
            let directCopy = try Data(contentsOf: location.appendingPathComponent(readme.lastPathComponent))
            let existing = try Data(contentsOf: location.appendingPathComponent(archive.lastPathComponent))
            let source = try Data(contentsOf: readme)
            precondition(directCopy == source && existing == original)
            print("Verified direct copy and existing file in", location.path)
            print("Read-back through macOS passed.")
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }
}
