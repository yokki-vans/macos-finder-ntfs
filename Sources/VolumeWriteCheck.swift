import Foundation

enum VolumeWriteCheck {
    static func run(_ mount: VolumeMount, device: String) throws {
        let directory = open(mount.url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw posixError() }
        defer { close(directory) }

        var info = statfs()
        guard fstatfs(directory, &info) == 0,
              VolumeMount.string(info.f_mntfromname) == "/dev/\(device)",
              VolumeMount.string(info.f_fstypename) == mount.type,
              withUnsafeBytes(of: info.f_fsid, { Data($0) }) == mount.filesystemID else { throw VolumeError.disappeared }
        guard info.f_flags & UInt32(MNT_RDONLY) == 0 else { throw posixError(EROFS) }

        let name = ".ntfs-finder-\(UUID().uuidString).tmp"
        let file = openat(directory, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var operationError: (any Error)?
        do {
            let expected = Data("NTFS Finder\n".utf8)
            try handle.write(contentsOf: expected)
            try handle.synchronize()
            try handle.seek(toOffset: 0)
            guard try handle.readToEnd() == expected else { throw posixError(EIO) }
            try handle.close()
        } catch { operationError = error }

        guard unlinkat(directory, name, 0) == 0 else {
            throw VolumeError.rejected(L10n.text("Could not remove the temporary test file.") + " \(name) — \(posixError().localizedDescription)")
        }
        if let operationError { throw operationError }
    }

    private static func posixError(_ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }
}
