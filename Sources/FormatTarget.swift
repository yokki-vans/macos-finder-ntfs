import DiskArbitration
import Foundation
import IOKit

enum FormatFailure: String, Error {
    case invalidTarget, targetChanged, permission, busy, unmount, process, formatter, integrity, verification
}

enum DiskIdentity {
    static func registryID(_ disk: DADisk) -> UInt64? {
        let media = DADiskCopyIOMedia(disk)
        guard media != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(media) }
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(media, &id) == KERN_SUCCESS ? id : nil
    }

    static func mountedDevices() -> Set<String>? {
        var entries: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&entries, MNT_NOWAIT)
        guard count > 0, let entries else { return nil }
        let names = (0..<Int(count)).compactMap { index -> String? in
            let source = withUnsafeBytes(of: entries[index].f_mntfromname) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            guard source.hasPrefix("/dev/") else { return nil }
            let name = String(source.dropFirst(5))
            return name.hasPrefix("rdisk") ? String(name.dropFirst()) : name
        }
        return Set(names)
    }
}

struct FormatTarget: Identifiable, Equatable {
    let id: UInt64
    let device: String
    let name: String
    let bytes: UInt64
    let sectorBytes: UInt64
    let startSector: UInt64
    let mountPath: String?
    let blockDevice: dev_t
    let isDiskImage: Bool

    static func validLabel(_ label: String) -> Bool {
        let normalized = label.precomposedStringWithCanonicalMapping
        return !normalized.isEmpty && normalized.utf16.count <= 32 &&
            normalized.rangeOfCharacter(from: .controlCharacters) == nil
    }

    init?(disk: DADisk, requireMounted: Bool = true) {
        guard let info = DADiskCopyDescription(disk) as? [String: Any],
              let id = DiskIdentity.registryID(disk),
              let device = info[kDADiskDescriptionMediaBSDNameKey as String] as? String,
              device.wholeMatch(of: /disk[0-9]+s[0-9]+/) != nil,
              info[kDADiskDescriptionMediaWholeKey as String] as? Bool == false,
              info[kDADiskDescriptionMediaLeafKey as String] as? Bool == true,
              info[kDADiskDescriptionMediaWritableKey as String] as? Bool == true,
              info[kDADiskDescriptionMediaEncryptedKey as String] as? Bool != true,
              let content = info[kDADiskDescriptionMediaContentKey as String] as? String,
              ["WINDOWS_NTFS", "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"].contains(content.uppercased()),
              let bytes = (info[kDADiskDescriptionMediaSizeKey as String] as? NSNumber)?.uint64Value,
              bytes >= 16 * 1024 * 1024,
              let sectorBytes = (info[kDADiskDescriptionMediaBlockSizeKey as String] as? NSNumber)?.uint64Value,
              [512, 1024, 2048, 4096].contains(sectorBytes), bytes.isMultiple(of: sectorBytes) else { return nil }

        let image = info[kDADiskDescriptionDeviceModelKey as String] as? String == "Disk Image"
        guard info[kDADiskDescriptionDeviceInternalKey as String] as? Bool == false || image else { return nil }

        let mount = info[kDADiskDescriptionVolumePathKey as String] as? URL
        if requireMounted {
            guard let mount, mount.deletingLastPathComponent().path == "/Volumes",
                  let kind = info[kDADiskDescriptionVolumeKindKey as String] as? String,
                  ["exfat", "msdos", "ntfs", "ttntfs"].contains(kind) else { return nil }
        }

        let media = DADiskCopyIOMedia(disk)
        guard media != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(media) }
        guard let base = IORegistryEntryCreateCFProperty(media, "Base" as CFString, nil, 0)?
            .takeRetainedValue() as? NSNumber,
            base.uint64Value.isMultiple(of: sectorBytes) else { return nil }

        var deviceInfo = stat()
        guard lstat("/dev/\(device)", &deviceInfo) == 0,
              deviceInfo.st_mode & S_IFMT == S_IFBLK else { return nil }

        self.id = id
        self.device = device
        self.bytes = bytes
        self.sectorBytes = sectorBytes
        self.startSector = base.uint64Value / sectorBytes
        self.mountPath = mount?.path
        self.blockDevice = deviceInfo.st_rdev
        self.isDiskImage = image
        name = info[kDADiskDescriptionVolumeNameKey as String] as? String ?? device
    }
}
