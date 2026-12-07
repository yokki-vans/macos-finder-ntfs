# NTFS Finder

Use Windows-formatted external drives in macOS Finder. NTFS Finder shows mounted volumes, verifies write access, and formats supported external partitions as NTFS. File access happens directly in Finder and other macOS apps.

**Requirements:** Apple silicon and macOS 27 or later. Writing to a mounted NTFS volume requires the separate TT NTFS Native file system extension. Formatting uses the included `mkntfs` tool.

## Install

1. Download `NTFS-Finder-macOS-arm64.zip` from [GitHub Releases](https://github.com/yokki-vans/macos-finder-ntfs/releases).
2. Unzip the archive, move **NTFS Finder.app** to Applications, and open it. Quit an older copy before replacing it.
3. For read/write access, install [TT NTFS Native](https://github.com/dr-kbadawi/ttntfs/releases) in Applications and open it once. The driver version used for release testing is **0.5.0 beta 1**.
4. In **System Settings → General → Login Items & Extensions → By Category → File System Extensions**, turn on **TT NTFS Native**. Reconnect the drive. The driver uses Apple's FSKit and works with standard startup security.

### Work with an NTFS drive

Open the drive from **Locations** in Finder or choose **Open in Finder** in NTFS Finder. Enable **External disks** in Finder's sidebar settings if the drive is hidden there. Once the extension is enabled and the drive is mounted, NTFS Finder can be closed.

**Verify Write Access** creates, writes, reads, and removes a temporary file at the root of the selected volume. macOS may ask for permission to access removable volumes. Eject the drive in Finder before disconnecting it. If the drive mounts read-only, shut down Windows completely and check the volume from Windows if necessary. BitLocker unlocking is outside the app's scope.

### Format a partition

**Formatting erases every file on the selected partition.** Make a backup before proceeding.

1. Click **Format as NTFS…** in NTFS Finder. In Finder windows that offer Services on the volume icon, the same command is available under **Services → Format as NTFS…**.
2. Select a mounted external partition and enter a volume name. The app supports eligible Microsoft Basic Data (GPT) and Windows_NTFS (MBR) partitions, including existing exFAT volumes with a compatible partition type.
3. Review the volume name, size, and device identifier in the confirmation, then choose **Erase and Format**. macOS asks for administrator approval for physical drives.
4. Eject and reconnect the drive. With the file system extension enabled, macOS can mount the new volume with write access.

The formatter preserves the partition table and other partitions. It quick-formats one existing partition and verifies the new NTFS boot record. Finder's built-in **Erase Disk** dialog uses Apple's own format list.

### Languages

The app follows the system or per-app language in **System Settings → General → Language & Region**. It covers [all 48 macOS 27 system-language variants](https://www.apple.com/macos/feature-availability/#system-language-system-language), represented by 38 translation catalogs. English is the fallback. The separate driver's interface uses its own translations.

## Build from source

Use Xcode 27 or later, Python 3.10 or later, and an Apple silicon Mac. The build downloads and checksum-verifies the pinned NTFS-3G source, builds `mkntfs`, and outputs `build/NTFS-Finder-macOS-arm64.zip`.

```sh
./build.sh
```

Add `--install` to copy the local build to Applications. The default build is signed to run locally. To build for distribution, use a Developer ID Application identity available to Xcode:

```sh
NTFSFINDER_SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' ./build.sh
```

Use Xcode Organizer's Developer ID distribution workflow to notarize a release. `Scripts/make-xcode-archive.py` prepares an Xcode archive and export options from a signed ZIP.

```sh
python3 Scripts/validate-localizations.py
python3 Scripts/test-disk-image.py '/Applications/NTFS Finder.app'
```

The integration test creates its own disposable disk image, verifies that a stale device identity is rejected, checks an exFAT-to-NTFS conversion with a Unicode volume name, compares the partition table and sibling partition byte-for-byte, and mounts the result.

## License

NTFS Finder is [MIT licensed](LICENSE). The bundled `mkntfs` utility is from [Tuxera NTFS-3G](https://github.com/tuxera/ntfs-3g) and is distributed under its own GPL terms. The exact corresponding source archive and its license are included in the app bundle. TT NTFS Native is installed separately under its upstream license.
