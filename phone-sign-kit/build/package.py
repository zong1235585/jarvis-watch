"""Package and verify the development-signable iPhone helper."""
# SPDX-License-Identifier: AGPL-3.0-or-later
from __future__ import annotations

import argparse
import os
from pathlib import Path
import plistlib
import struct
import zipfile


def package_source(stage: Path, kit: Path, output: Path) -> None:
    roots = [(stage / "SideStore", "SideStore"), (stage / "PersonalBuild", "PersonalBuild")]
    roots.extend((kit / name, f"phone-sign-kit/{name}") for name in ("build", "feature", "ui"))
    exclude = {".git", ".build", "__pycache__", "NativeIDevice.xcframework", "target",
               "SideStore.xcarchive", ".swiftpm"}
    required = ["SideStore/LICENSE", "PersonalBuild/SOURCE.md", "phone-sign-kit/build/build.sh",
                "phone-sign-kit/feature/apply.py", "phone-sign-kit/ui/apply.py",
                "SideStore/NativeIDeviceSource/Cargo.lock"]
    with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as archive:
        for root, prefix in roots:
            if not root.is_dir():
                raise FileNotFoundError(root)
            for directory, children, filenames in os.walk(root):
                children[:] = sorted(name for name in children if name not in exclude)
                for filename in sorted(filenames):
                    path = Path(directory, filename)
                    if filename == ".DS_Store" or path.suffix in {".pyc", ".pyo"}:
                        continue
                    if path.is_symlink():
                        raise ValueError(f"Unexpected symlink in sources: {path}")
                    if filename == "CodeSigning.xcconfig" or path.suffix in {".p12", ".mobileprovision"}:
                        raise ValueError(f"Unexpected personal signing material: {filename}")
                    archive.write(path, f"{prefix}/{path.relative_to(root).as_posix()}")
        for name in required:
            archive.getinfo(name)
    with zipfile.ZipFile(output) as archive:
        if archive.testzip() is not None:
            raise ValueError("The generated source archive failed its CRC check")


def verify_ipa(ipa: Path, feature: bool = False) -> None:
    with zipfile.ZipFile(ipa) as archive:
        names = set(archive.namelist())
        if archive.testzip() is not None:
            raise ValueError("IPA failed its CRC check")
        for name in names:
            if name.endswith(("/embedded.mobileprovision", ".p12")):
                raise ValueError(f"Unexpected personal signing material: {name}")
        for bundle in ("Payload/SideStore.app", "Payload/SideStore.app/PlugIns/AltWidgetExtension.appex"):
            info = plistlib.loads(archive.read(bundle + "/Info.plist"))
            if "iPhoneOS" not in info.get("CFBundleSupportedPlatforms", []):
                raise ValueError(f"{bundle} is not an iPhoneOS bundle")
            filename = bundle + "/" + info["CFBundleExecutable"]
            with archive.open(filename) as file:
                header = file.read(8)
            # The pinned Xcode project targets 64-bit iPhone devices.
            if struct.unpack("<II", header) != (0xFEEDFACF, 0x0100000C):
                raise ValueError(f"{filename} is not a thin arm64 Mach-O")
            if feature and bundle.endswith("/SideStore.app"):
                executable = archive.read(filename)
                label = "Подписать приложение для Watch"
                if not any(label.encode(enc) in executable for enc in ("utf-8", "utf-16le")):
                    raise ValueError("Compiled iPhone app is missing the standalone signer menu")
        archive.getinfo("Payload/SideStore.app/SideBackup.ipa")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    pack = commands.add_parser("source")
    for argument in ("stage", "kit", "output"):
        pack.add_argument(argument, type=Path)
    verify = commands.add_parser("verify")
    verify.add_argument("ipa", type=Path)
    verify.add_argument("--feature", action="store_true")
    args = parser.parse_args()
    if args.command == "source":
        package_source(args.stage, args.kit, args.output)
    else:
        verify_ipa(args.ipa, args.feature)
