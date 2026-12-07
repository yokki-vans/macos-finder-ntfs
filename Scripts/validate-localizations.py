import json
import plistlib
import re
import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
RESOURCES = ROOT / "Resources"
LOCALES = json.loads((RESOURCES / "locales.json").read_text())
INFO = plistlib.loads((ROOT / "Info.plist").read_bytes())
SERVICE_TITLE = INFO["NSServices"][0]["NSMenuItem"]["default"]
USAGE_KEY = "NSRemovableVolumesUsageDescription"


def read_strings(path):
    result = subprocess.run(["/usr/bin/plutil", "-convert", "json", "-o", "-", str(path)],
                            check=True, capture_output=True)
    values = json.loads(result.stdout)
    for key, value in values.items():
        if not isinstance(value, str) or not value.strip() or re.search(r"\[\s*\d{3}\s*\]", value):
            raise ValueError(f"{path}: invalid translation for {key!r}")
    return values


def main():
    expected = set()
    for source in (ROOT / "Sources").glob("*.swift"):
        expected.update(re.findall(r'L10n\.text\("([^"]+)"\)', source.read_text()))

    languages = set(LOCALES.values())
    folders = {folder.stem for folder in RESOURCES.glob("*.lproj")}
    if folders != languages:
        raise ValueError(f"Language catalogs differ from locales.json: {folders ^ languages}")

    for language in sorted(languages):
        directory = RESOURCES / f"{language}.lproj"
        catalog = read_strings(directory / "Localizable.strings")
        if set(catalog) != expected:
            raise ValueError(f"{language}: missing {expected - catalog.keys()}; extra {catalog.keys() - expected}")
        if read_strings(directory / "ServicesMenu.strings") != {SERVICE_TITLE: catalog[SERVICE_TITLE]}:
            raise ValueError(f"{language}: Finder service title differs from the in-app action")
        if set(read_strings(directory / "InfoPlist.strings")) != {USAGE_KEY}:
            raise ValueError(f"{language}: removable-volume privacy text is missing")

    print(f"Validated {len(expected)} UI strings in {len(languages)} translations for {len(LOCALES)} macOS locales.")


if __name__ == "__main__":
    main()
