#!/usr/bin/env python3
"""Verify unsigned MolanMusic IPA integrity before release."""
import plistlib
import struct
import sys
import zipfile


def main():
    if len(sys.argv) < 2:
        sys.exit("Usage: verify.py <path-to-ipa>")
    ipa_path = sys.argv[1]

    with zipfile.ZipFile(ipa_path, "r") as zf:
        names = set(zf.namelist())
        plist_name = "Payload/MolanMusic.app/Info.plist"
        bin_name = "Payload/MolanMusic.app/MolanMusic"
        assert plist_name in names, "Missing Info.plist"
        assert bin_name in names, "Missing MolanMusic binary"

        info = plistlib.loads(zf.read(plist_name))
        assert info.get("CFBundleIdentifier") == "com.leoter.molanmusic", f"Unexpected bundle ID: {info.get('CFBundleIdentifier')}"
        assert info.get("CFBundleDisplayName") == "墨澜音乐", f"Unexpected display name: {info.get('CFBundleDisplayName')}"
        bg = info.get("UIBackgroundModes", [])
        assert "audio" in bg, f"Missing background audio mode: {bg}"
        ats = info.get("NSAppTransportSecurity", {})
        assert ats.get("NSAllowsArbitraryLoads") is True, f"Missing ATS arbitrary loads: {ats}"
        assert info.get("UIFileSharingEnabled") is True, "Missing UIFileSharingEnabled"

        binary = zf.read(bin_name)
        magic = struct.unpack("<I", binary[:4])[0]
        assert magic in (0xFEEDFACF, 0xCAFEBABE, 0xBEBAFECA), f"Invalid Mach-O magic: {hex(magic)}"

        has_assets = any(n.endswith("Assets.car") for n in names)
        assert has_assets, "Missing compiled Assets.car (AppIcon)"

        print(f"OK: {ipa_path}")
        print(f"  BundleID: {info['CFBundleIdentifier']} | Version: {info.get('CFBundleShortVersionString')}")
        print(f"  Binary:   {len(binary):,} bytes | Mach-O magic: {hex(magic)}")
        print(f"  BG Modes: {bg} | ATS HTTP: {ats.get('NSAllowsArbitraryLoads')}")


if __name__ == "__main__":
    main()
