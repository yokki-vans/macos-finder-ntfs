import DiskArbitration
import Foundation

func runChild(_ executable: String, arguments: [String], deviceFD: Int32? = nil) throws {
    var strings = ([executable] + arguments).map { strdup($0) }
    defer { strings.forEach { free($0) } }
    guard strings.allSatisfy({ $0 != nil }) else { throw FormatFailure.process }
    strings.append(nil)

    var actions: posix_spawn_file_actions_t?
    guard posix_spawn_file_actions_init(&actions) == 0 else { throw FormatFailure.process }
    defer { posix_spawn_file_actions_destroy(&actions) }
    if let deviceFD {
        guard posix_spawn_file_actions_adddup2(&actions, deviceFD, 3) == 0 else {
            throw FormatFailure.process
        }
    }

    var pid: pid_t = 0
    let start = posix_spawn(&pid, executable, &actions, nil, &strings, environ)
    guard start == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(start)) }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 {
        guard errno == EINTR else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }
    guard status == 0 else {
        throw deviceFD == nil ? FormatFailure.unmount : FormatFailure.formatter
    }
}

final class ClaimResult {
    let continuation: CheckedContinuation<Bool, Never>
    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
}

func claim(_ disk: DADisk) async -> Bool {
    await withCheckedContinuation { continuation in
        let context = Unmanaged.passRetained(ClaimResult(continuation)).toOpaque()
        DADiskClaim(disk, DADiskClaimOptions(kDADiskClaimOptionDefault), { _, _ in
            Unmanaged.passRetained(DADissenterCreate(kCFAllocatorDefault, DAReturn(kDAReturnBusy), nil))
        }, nil, { _, dissenter, context in
            guard let context else { return }
            Unmanaged<ClaimResult>.fromOpaque(context).takeRetainedValue().continuation.resume(returning: dissenter == nil)
        }, context)
    }
}

func format(_ args: [String]) async throws {
    guard args.count == 4, let expectedID = UInt64(args[2]), FormatTarget.validLabel(args[3]),
          args[1].wholeMatch(of: /disk[0-9]+s[0-9]+/) != nil,
          let session = DASessionCreate(kCFAllocatorDefault) else { throw FormatFailure.invalidTarget }
    let device = args[1]
    let label = args[3]

    func current(mounted: Bool) throws -> (DADisk, FormatTarget) {
        guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, device),
              let target = FormatTarget(disk: disk, requireMounted: mounted), target.id == expectedID else {
            throw FormatFailure.targetChanged
        }
        return (disk, target)
    }

    let (_, original) = try current(mounted: true)
    let formatter = URL(filePath: args[0]).deletingLastPathComponent().appending(path: "mkntfs").path
    let writableImage = original.isDiskImage && access("/dev/\(device)", W_OK) == 0
    guard FileManager.default.isExecutableFile(atPath: formatter), geteuid() == 0 || writableImage else {
        throw FormatFailure.permission
    }

    DASessionSetDispatchQueue(session, DispatchQueue(label: "ntfs-finder.format"))
    defer { DASessionSetDispatchQueue(session, nil) }
    try runChild("/usr/sbin/diskutil", arguments: ["unmount", device])
    let (disk, _) = try current(mounted: false)
    guard await claim(disk) else { throw FormatFailure.busy }
    defer { DADiskUnclaim(disk) }

    let fd = open("/dev/\(device)", O_RDWR | O_EXCL | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw errno == EBUSY ? FormatFailure.busy : FormatFailure.permission }
    defer { close(fd) }
    let inherited = fcntl(fd, F_DUPFD_CLOEXEC, 4)
    guard inherited >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    defer { close(inherited) }

    var info = stat()
    let (_, target) = try current(mounted: false)
    guard target.mountPath == nil, DiskIdentity.mountedDevices()?.contains(device) == false,
          target.bytes == original.bytes, target.sectorBytes == original.sectorBytes,
          target.startSector == original.startSector, target.blockDevice == original.blockDevice,
          fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFBLK, info.st_rdev == original.blockDevice else {
        throw FormatFailure.targetChanged
    }

    let start = target.startSector <= UInt64(UInt32.max) ? target.startSector : 0
    try runChild(formatter, arguments: ["-F", "-Q", "-L", label, "-s", String(target.sectorBytes),
                                       "-p", String(start), "/dev/fd/3", String(target.bytes / target.sectorBytes)],
                 deviceFD: inherited)
    guard fsync(fd) == 0 else { throw FormatFailure.verification }
    let sectorBytes = Int(target.sectorBytes)
    var bootSector = [UInt8](repeating: 0, count: sectorBytes)
    guard pread(fd, &bootSector, sectorBytes, 0) == sectorBytes,
          bootSector[3..<11].elementsEqual("NTFS    ".utf8),
          bootSector[510] == 0x55, bootSector[511] == 0xaa else {
        throw FormatFailure.verification
    }
}

do {
    // mkntfs decodes labels using the caller's locale, including in the administrator session.
    setenv("LC_ALL", "en_US.UTF-8", 1)
    try await format(CommandLine.arguments)
} catch {
    let failure = error as? FormatFailure ?? .process
    FileHandle.standardError.write(Data("NTFS_FINDER_ERROR=\(failure.rawValue)\n".utf8))
    exit(1)
}
