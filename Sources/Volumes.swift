import AppKit
import DiskArbitration
import FSKit
import SwiftUI

struct NTFSVolume: Identifiable, Equatable {
    let id: UInt64
    let device: String
    let name: String
    let size: Int64?
    let mount: VolumeMount?
    let usesTTDriver: Bool
}

struct VolumeMount: Equatable {
    let url: URL
    let readOnly: Bool
    let type: String
    let filesystemID: Data

    init?(url: URL, device: String) {
        var info = statfs()
        guard statfs(url.path, &info) == 0,
              Self.string(info.f_mntfromname) == "/dev/\(device)" else { return nil }
        self.url = url
        readOnly = info.f_flags & UInt32(MNT_RDONLY) != 0
        type = Self.string(info.f_fstypename)
        filesystemID = withUnsafeBytes(of: info.f_fsid) { Data($0) }
    }

    static func string<T>(_ field: T) -> String {
        withUnsafeBytes(of: field) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

enum VolumeError: LocalizedError {
    case disappeared, unexpectedMount, rejected(String)

    var errorDescription: String? {
        switch self {
        case .disappeared: L10n.text("The volume was disconnected or changed.")
        case .unexpectedMount: L10n.text("macOS did not provide an NTFS mount point.")
        case .rejected(let reason): reason
        }
    }
}

private let diskOperationFinished: DADiskMountCallback = { _, dissenter, context in
    guard let context else { return }
    let result = Unmanaged<OperationResult>.fromOpaque(context).takeRetainedValue()
    if let dissenter {
        let detail = DADissenterGetStatusString(dissenter).map { $0 as String }
        let code = DADissenterGetStatus(dissenter)
        result.continuation.resume(throwing: VolumeError.rejected(detail ?? L10n.text("macOS declined the operation.") + " (\(code))"))
    } else {
        result.continuation.resume()
    }
}

private final class OperationResult {
    let continuation: CheckedContinuation<Void, any Error>
    init(_ continuation: CheckedContinuation<Void, any Error>) { self.continuation = continuation }
}

@MainActor
final class Volumes: ObservableObject {
    enum DriverState { case missing, disabled, enabled, unknown }
    enum Action { case mount, unmount, verify }

    static let driverURL = URL(filePath: "/Applications/TT NTFS Native.app")
    static let driverIdentifier = "ch.techtag.ntfs.extension"
    static let releaseURL = URL(string: "https://github.com/dr-kbadawi/ttntfs/releases/tag/v0.5.0-beta.1")!

    @Published private(set) var items: [NTFSVolume] = []
    @Published private var reportedDriver: DriverState = .unknown
    @Published private(set) var busy: UInt64?
    @Published private(set) var verified: Set<UInt64> = []
    @Published private(set) var messages: [UInt64: String] = [:]
    let session: DASession? = DASessionCreate(kCFAllocatorDefault)
    private var started = false

    var driver: DriverState {
        items.contains { $0.usesTTDriver && $0.mount != nil } ? .enabled : reportedDriver
    }

    func start() {
        guard !started, let session else { return }
        started = true
        DASessionSetDispatchQueue(session, .main)
        // The model lives for the app's lifetime, as does its Disk Arbitration session.
        let context = Unmanaged.passUnretained(self).toOpaque()
        DARegisterDiskAppearedCallback(session, nil, { disk, context in
            MainActor.assumeIsolated { Volumes.model(context)?.update(disk) }
        }, context)
        DARegisterDiskDescriptionChangedCallback(session, nil, nil, { disk, _, context in
            MainActor.assumeIsolated { Volumes.model(context)?.update(disk) }
        }, context)
        DARegisterDiskDisappearedCallback(session, nil, { disk, context in
            MainActor.assumeIsolated { Volumes.model(context)?.remove(disk) }
        }, context)
    }

    private static func model(_ context: UnsafeMutableRawPointer?) -> Volumes? {
        context.map { Unmanaged<Volumes>.fromOpaque($0).takeUnretainedValue() }
    }

    func refreshDriver() async {
        guard FileManager.default.fileExists(atPath: Self.driverURL.path) else {
            reportedDriver = .missing
            return
        }
        do {
            let extensions = try await FSClient.shared.installedExtensions
            let module = extensions.first { $0.bundleIdentifier == Self.driverIdentifier }
            // macOS can hide other developers' FSKit modules from this API.
            reportedDriver = module.map { $0.isEnabled ? .enabled : .disabled } ?? .unknown
        } catch {
            reportedDriver = .unknown
        }
    }

    func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension?ExtensionItems")!)
    }

    func reveal(_ item: NTFSVolume) {
        do {
            let current = try currentVolume(item)
            guard let mount = current.mount else { throw VolumeError.unexpectedMount }
            guard NSWorkspace.shared.open(mount.url) else {
                throw VolumeError.rejected(L10n.text("Could not open the volume in Finder."))
            }
        } catch { messages[item.id] = error.localizedDescription }
    }

    func perform(_ action: Action, on item: NTFSVolume) async {
        guard busy == nil else { return }
        busy = item.id
        messages[item.id] = nil
        defer { busy = nil }
        do {
            let current = try currentVolume(item)
            switch action {
            case .mount:
                if let mount = current.mount {
                    guard mount.readOnly else { return }
                    try await changeMount(item, mounting: false)
                }
                try await changeMount(item, mounting: true)
                guard let mount = try currentVolume(item).mount else { throw VolumeError.unexpectedMount }
                if mount.readOnly {
                    messages[item.id] = L10n.text("The volume mounted read-only. Check the extension, then reconnect the drive.")
                }
            case .unmount:
                try await changeMount(item, mounting: false)
            case .verify:
                guard let mount = current.mount, !mount.readOnly else { throw VolumeError.unexpectedMount }
                verified.remove(item.id)
                try await Task.detached(priority: .userInitiated) {
                    try VolumeWriteCheck.run(mount, device: item.device)
                }.value
                if try currentVolume(item).mount == mount { verified.insert(item.id) }
            }
        } catch where items.contains(where: { $0.id == item.id }) {
            messages[item.id] = error.localizedDescription
        } catch {
            // The disk disappeared while the operation was running.
        }
    }

    private func currentVolume(_ item: NTFSVolume) throws -> NTFSVolume {
        let disk = try currentDisk(item)
        guard let current = snapshot(disk) else { throw VolumeError.disappeared }
        return current
    }

    private func currentDisk(_ item: NTFSVolume) throws -> DADisk {
        guard let session,
              let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, item.device),
              DiskIdentity.registryID(disk) == item.id else { throw VolumeError.disappeared }
        return disk
    }

    private func changeMount(_ item: NTFSVolume, mounting: Bool) async throws {
        let disk = try currentDisk(item)
        verified.remove(item.id)
        try await withCheckedThrowingContinuation { continuation in
            let context = Unmanaged.passRetained(OperationResult(continuation)).toOpaque()
            if mounting {
                DADiskMount(disk, nil, DADiskMountOptions(kDADiskMountOptionDefault), diskOperationFinished, context)
            } else {
                DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionDefault), diskOperationFinished, context)
            }
        }
        if let current = try? currentDisk(item) { update(current) }
    }

    private func update(_ disk: DADisk) {
        guard let id = DiskIdentity.registryID(disk) else { return }
        guard let volume = snapshot(disk) else { remove(id); return }
        if let index = items.firstIndex(where: { $0.id == id }) {
            if items[index].mount != volume.mount { verified.remove(id) }
            if items[index] != volume { items[index] = volume }
        } else {
            items.append(volume)
            items.sort { $0.device.localizedStandardCompare($1.device) == .orderedAscending }
        }
    }

    private func remove(_ disk: DADisk) {
        if let id = DiskIdentity.registryID(disk) { remove(id); return }
        if let name = Self.deviceName(disk),
           let item = items.first(where: { $0.device == name }),
           (try? currentDisk(item)) == nil { remove(item.id) }
    }

    private func remove(_ id: UInt64) {
        if let index = items.firstIndex(where: { $0.id == id }) { items.remove(at: index) }
        if verified.contains(id) { verified.remove(id) }
        if messages[id] != nil { messages[id] = nil }
    }

    private func snapshot(_ disk: DADisk) -> NTFSVolume? {
        guard let info = DADiskCopyDescription(disk) as? [String: Any],
              let device = Self.deviceName(disk), let id = DiskIdentity.registryID(disk) else { return nil }
        let external = info[kDADiskDescriptionDeviceInternalKey as String] as? Bool == false
        let diskImage = info[kDADiskDescriptionDeviceModelKey as String] as? String == "Disk Image"
        guard external || diskImage else { return nil }

        let url = info[kDADiskDescriptionVolumePathKey as String] as? URL
        let mount = url.flatMap { VolumeMount(url: $0, device: device) }
        let kind = info[kDADiskDescriptionVolumeKindKey as String] as? String
        let previous = items.first { $0.id == id }
        let formats: Set<String> = ["ntfs", "ttntfs"]
        if let mount {
            guard formats.contains(mount.type) || formats.contains(kind ?? "") else { return nil }
        } else if let kind {
            guard formats.contains(kind) else { return nil }
        } else {
            guard previous != nil else { return nil }
        }

        let name = info[kDADiskDescriptionVolumeNameKey as String] as? String
        let size = (info[kDADiskDescriptionMediaSizeKey as String] as? NSNumber)?.int64Value
        return NTFSVolume(id: id, device: device,
                          name: name ?? previous?.name ?? device, size: size, mount: mount,
                          usesTTDriver: kind == "ttntfs" || mount?.type == "ttntfs")
    }

    private static func deviceName(_ disk: DADisk) -> String? {
        DADiskGetBSDName(disk).map { String(cString: $0) }
    }

}
