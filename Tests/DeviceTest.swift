// Build only with -DDEVICE_TEST. Accepts a mounted virtual NTFS test image.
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
            let plan = try Plan(sources: [archive], folder: "Test " + UUID().uuidString)
            let url = try drive.transfer(plan) { print($0.stage) }
            let copy = try Data(contentsOf: url.appendingPathComponent(archive.lastPathComponent))
            let original = try Data(contentsOf: archive)
            precondition(copy == original)
            print("Read-back through macOS passed.")
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }
}
