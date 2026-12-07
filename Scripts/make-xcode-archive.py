"""Package a Developer ID build for Xcode's direct-distribution workflow."""

import datetime
import plistlib
import subprocess
import sys
from pathlib import Path


def write_plist(path, data):
    path.write_bytes(plistlib.dumps(data))


zip_path, archive, options = map(Path, sys.argv[1:])
applications = archive / "Products" / "Applications"
applications.mkdir(parents=True)
subprocess.run(["/usr/bin/ditto", "-x", "-k", str(zip_path), str(applications)], check=True)
app = applications / "NTFS Finder.app"
subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], check=True)

signature = subprocess.run(["/usr/bin/codesign", "-dvv", str(app)], capture_output=True, text=True, check=True)
fields = [line.partition("=") for line in signature.stderr.splitlines()]
team = next(value for key, _, value in fields if key == "TeamIdentifier" and value != "not set")
identity = next(value for key, _, value in fields if key == "Authority" and value.startswith("Developer ID Application:"))
info = plistlib.loads((app / "Contents" / "Info.plist").read_bytes())

write_plist(archive / "Info.plist", {
    "ArchiveVersion": 2,
    "CreationDate": datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None),
    "Name": "NTFS Finder",
    "SchemeName": "NTFS Finder",
    "ApplicationProperties": {
        "ApplicationPath": "Applications/NTFS Finder.app",
        "Architectures": ["arm64"],
        "CFBundleIdentifier": info["CFBundleIdentifier"],
        "CFBundleShortVersionString": info["CFBundleShortVersionString"],
        "CFBundleVersion": info["CFBundleVersion"],
        "SigningIdentity": identity,
        "Team": team,
    },
})
write_plist(options, {
    "destination": "upload",
    "method": "developer-id",
    "signingCertificate": identity,
    "signingStyle": "manual",
    "teamID": team,
    "uploadSymbols": False,
})
