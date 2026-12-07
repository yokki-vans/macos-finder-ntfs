import Foundation

enum FormatRunner {
    // Copy first, then verify and run from a root-owned directory. The GUI's
    // signed executable pins both hashes, and the verified copies cannot be
    // replaced by the invoking user between verification and execution.
    private static let privilegedScript = #"""
    set -eu
    umask 077
    if [ "$#" -ne 7 ] || [ "$(/usr/bin/id -u)" -ne 0 ]; then
        echo NTFS_FINDER_ERROR=permission >&2
        exit 1
    fi
    stage=$(/usr/bin/mktemp -d /private/tmp/ntfs-finder-helper.XXXXXXXX)
    trap '/bin/rm -r -- "$stage"' EXIT
    trap 'exit 1' HUP INT TERM
    if ! /bin/cp -X "$1" "$stage/NTFSFormatHelper" ||
       ! /bin/cp -X "$2" "$stage/mkntfs" ||
       ! /usr/bin/codesign --verify --strict -R="cdhash H\"$3\"" "$stage/NTFSFormatHelper" ||
       ! /usr/bin/codesign --verify --strict -R="cdhash H\"$4\"" "$stage/mkntfs"; then
        echo NTFS_FINDER_ERROR=integrity >&2
        exit 1
    fi
    /bin/chmod 700 "$stage/NTFSFormatHelper" "$stage/mkntfs"
    "$stage/NTFSFormatHelper" "$5" "$6" "$7"
    """#

    static func run(formatter: URL, volume: FormatTarget, label: String) -> String? {
        let process = Process()
        let output = Pipe()
        let arguments = [volume.device, String(volume.id), label]
        if volume.isDiskImage {
            process.executableURL = formatter
            process.arguments = arguments
        } else {
            process.executableURL = URL(filePath: "/usr/bin/osascript")
            process.arguments = ["-e", """
            on run argv
                set commandLine to "/bin/sh -c " & quoted form of (item 1 of argv) & " ntfs-finder"
                repeat with position from 2 to count of argv
                    set commandLine to commandLine & " " & quoted form of (item position of argv)
                end repeat
                do shell script commandLine with administrator privileges
            end run
            """, privilegedScript, formatter.path,
                 formatter.deletingLastPathComponent().appending(path: "mkntfs").path,
                 HelperSignatures.formatter, HelperSignatures.mkntfs] + arguments
        }
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            let data = try output.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            guard process.terminationStatus != 0 else { return nil }
            let diagnostics = String(decoding: data, as: UTF8.self)
            if diagnostics.contains("(-128)") { return L10n.text("Formatting was cancelled.") }
            return message(in: diagnostics)
        } catch {
            return L10n.text("Could not start the formatting helper.")
        }
    }

    private static func message(in diagnostics: String) -> String {
        let marker = /NTFS_FINDER_ERROR=([a-zA-Z]+)/
        let failure = diagnostics.firstMatch(of: marker).flatMap { FormatFailure(rawValue: String($0.1)) }
        return switch failure {
        case .invalidTarget, .targetChanged: L10n.text("The partition is unavailable or has changed. Reconnect the drive and select it again.")
        case .permission: L10n.text("The partition could not be opened for writing. Check administrator access and write protection.")
        case .busy, .unmount: L10n.text("The volume is in use. Close apps using it and try again.")
        case .integrity: L10n.text("The formatting tools failed signature validation. Reinstall NTFS Finder.")
        case .verification: L10n.text("The new NTFS boot record could not be verified. The partition may have changed.")
        case .formatter: L10n.text("Formatting failed. The partition may have changed.")
        case .process, nil: L10n.text("Could not start the formatting helper.")
        }
    }
}
