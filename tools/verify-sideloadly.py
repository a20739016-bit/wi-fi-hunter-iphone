"""Verify the device app in an IPA locally, without signing it or extracting it to disk."""
import hashlib
import pathlib
import plistlib
import struct
import sys
import zipfile


def check_iphone_executable(blob):
    # Thin Mach-O, MH_EXECUTE, ARM64. Simulator executables also come in ARM64.
    magic, arch, _, kind, count, size, _, _ = struct.unpack_from("<8I", blob)
    if (magic, arch, kind) != (0xFEEDFACF, 0x0100000C, 2):
        raise ValueError("Expected a 64-bit arm64 executable")
    end = 32 + size
    if end > len(blob):
        raise ValueError("Truncated load commands")
    offset = 32
    platforms = []
    for _ in range(count):
        cmd, length = struct.unpack_from("<II", blob, offset)
        if length < 8 or offset + length > end:
            raise ValueError("Malformed Mach-O command")
        if cmd == 0x32:  # LC_BUILD_VERSION
            platforms.append(struct.unpack_from("<I", blob, offset + 8)[0])
        offset += length
    if offset != end or platforms != [2]:  # PLATFORM_IOS, not PLATFORM_IOSSIMULATOR
        raise ValueError("Expected a device build for iOS")


def check_background_modes(info):
    """Validate the device app's resolved plist, not the Xcode project template."""
    build = info["CFBundleVersion"]
    if info["CFBundleShortVersionString"] == "0.25.0" and build != "41":
        raise ValueError("Expected build 41 for version 0.25.0")
    if int(build) < 41:
        return
    expected = ["bluetooth-central", "bluetooth-peripheral"]
    if int(build) >= 56:
        expected.append("location")
        if "в фоне" not in info.get("NSLocationWhenInUseUsageDescription",""):
            raise ValueError("Missing explanation of active background location sharing")
    modes = info.get("UIBackgroundModes")
    if not isinstance(modes, list) or len(modes) != len(expected) or not all(m in modes for m in expected):
        raise ValueError("Unexpected UIBackgroundModes. Required " + ", ".join(expected))
    print("PASS iOS background modes " + ", ".join(expected))


def inspect(path):
    prefix = "Payload/Hunter.app/"
    with zipfile.ZipFile(path) as z:
        if z.testzip() or len(set(z.namelist())) != len(z.namelist()):
            raise ValueError("Corrupt or duplicate entries")
        info = plistlib.loads(z.read(prefix + "Info.plist"))
        if info["CFBundleIdentifier"] != "org.nearbyhunter.prototype" or info["CFBundleExecutable"] != "Hunter":
            raise ValueError("Wrong app")
        if info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]:
            raise ValueError("Missing iPhoneOS platform")
        check_background_modes(info)
        for field in ("NSBluetoothAlwaysUsageDescription", "NSLocalNetworkUsageDescription",
                      "NSLocationWhenInUseUsageDescription", "NSBonjourServices"):
            if not info.get(field):
                raise ValueError("Missing " + field)
        if not z.read(prefix + "THIRD_PARTY_NOTICES.txt"):
            raise ValueError("Missing notices")
        executable = z.read(prefix + "Hunter")
        check_iphone_executable(executable)
        print("iPhoneOS arm64", info["CFBundleIdentifier"], info["CFBundleShortVersionString"],
              "build", info["CFBundleVersion"], "minimum iOS", info.get("MinimumOSVersion"))
        print("Binary bytes:", len(executable), "Bonjour:", info["NSBonjourServices"])
        print("Embedded provisioning profile:", prefix + "embedded.mobileprovision" in z.namelist())
    print("IPA bytes:", path.stat().st_size, "SHA-256:", hashlib.sha256(path.read_bytes()).hexdigest())


if __name__ == "__main__":
    inspect(pathlib.Path(sys.argv[1]))
