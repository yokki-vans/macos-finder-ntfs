"""Exercise the bundled formatter on a disposable disk image."""

import hashlib
import os
import plistlib
import re
import struct
import subprocess
import sys
import tempfile
from pathlib import Path


DISKUTIL = "/usr/sbin/diskutil"
BLOCK_SIZE = 512
START_SECTOR = 2048
PARTITION_SECTORS = 131072
SIBLING_START = START_SECTOR + PARTITION_SECTORS
SIBLING_SECTORS = 32768
PROBE = """
import DiskArbitration
import IOKit
import Foundation
let session = DASessionCreate(kCFAllocatorDefault)!
let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, CommandLine.arguments.last!)!
let media = DADiskCopyIOMedia(disk)
var id: UInt64 = 0
precondition(media != IO_OBJECT_NULL && IORegistryEntryGetRegistryEntryID(media, &id) == KERN_SUCCESS)
IOObjectRelease(media)
print(id)
"""


def plist(*arguments):
    return plistlib.loads(subprocess.check_output(arguments))


def read_sibling(image):
    with image.open("rb") as handle:
        handle.seek(SIBLING_START * BLOCK_SIZE)
        return hashlib.sha256(handle.read(SIBLING_SECTORS * BLOCK_SIZE)).digest()


def seed_image(image):
    mbr = bytearray(BLOCK_SIZE)
    for index, (start, sectors) in enumerate(((START_SECTOR, PARTITION_SECTORS), (SIBLING_START, SIBLING_SECTORS))):
        struct.pack_into("<B3sB3sII", mbr, 446 + index * 16, 0, b"\x00\x02\x00", 7, b"\xfe\xff\xff", start, sectors)
    mbr[-2:] = b"\x55\xaa"
    with image.open("xb") as handle:
        handle.write(mbr)
        handle.truncate((SIBLING_START + SIBLING_SECTORS) * BLOCK_SIZE)
        handle.seek(SIBLING_START * BLOCK_SIZE)
        handle.write(b"NTFS Finder sibling partition test")
    return mbr


def attach(image):
    attached = plist(DISKUTIL, "image", "attach", "--noMount", "--plist", str(image))["system-entities"]
    disk = attached[0]["dev-entry"].removeprefix("/dev/")
    assert re.fullmatch(r"disk[0-9]+", disk), attached
    disk_info = plist(DISKUTIL, "info", "-plist", disk)
    assert disk_info["BusProtocol"] == "Disk Image" and disk_info["WholeDisk"], disk_info
    assert any(x["dev-entry"].removeprefix("/dev/") == f"{disk}s1" for x in attached), attached
    return disk


def main(app):
    helper = app / "Contents" / "MacOS" / "NTFSFormatHelper"
    with tempfile.TemporaryDirectory(prefix="ntfs-finder-test-") as folder:
        image = Path(folder) / "test.img"
        mbr = seed_image(image)
        sibling = read_sibling(image)
        disk = attach(image)
        target = f"{disk}s1"
        try:
            subprocess.run([DISKUTIL, "eraseVolume", "ExFAT", "NTFSTEST", target], check=True)
            assert plist(DISKUTIL, "info", "-plist", target)["FilesystemType"] == "exfat"

            disk_id = subprocess.check_output(["/usr/bin/xcrun", "swift", "-e", PROBE, target], text=True).strip()
            assert disk_id.isdecimal() and int(disk_id) > 1
            wrong = subprocess.run([helper, target, str(int(disk_id) + 1), "Rejected"], capture_output=True)
            assert wrong.returncode != 0 and b"NTFS_FINDER_ERROR=targetChanged" in wrong.stderr
            assert plist(DISKUTIL, "info", "-plist", target)["FilesystemType"] == "exfat"

            label = "NTFS Test Ω"
            subprocess.run([helper, target, disk_id, label], check=True)
        finally:
            subprocess.run([DISKUTIL, "eject", disk], check=True)

        with image.open("rb") as handle:
            assert handle.read(BLOCK_SIZE) == mbr
            handle.seek(START_SECTOR * BLOCK_SIZE)
            boot_sector = handle.read(BLOCK_SIZE)
            assert boot_sector[3:11] == b"NTFS    " and boot_sector[510:] == b"\x55\xaa"
        assert read_sibling(image) == sibling

        disk = attach(image)
        try:
            subprocess.run([DISKUTIL, "mount", f"{disk}s1"], check=True)
            candidate = plist(DISKUTIL, "info", "-plist", f"{disk}s1")
            assert candidate["VolumeName"] == label and candidate["MountPoint"].startswith("/Volumes/"), candidate
            assert os.path.isdir(candidate["MountPoint"])
        finally:
            subprocess.run([DISKUTIL, "eject", disk], check=True)
    print("ExFAT to NTFS, stale-device rejection, sibling partition preservation, and NTFS remount passed.")


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve())
