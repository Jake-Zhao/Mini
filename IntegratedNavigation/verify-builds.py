#!/usr/bin/env python3
"""Build isolated unsigned cockpit variants and check their actual app bundles."""

import argparse
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
APP_INFO = HERE.parent / "App/Info.plist"
FIXTURE = {
    "MINI_AMAP_IOS_KEY": "offline-fixture-key",
    "MINI_COMMUTE_MORNING_QUERY": "offline-fixture-morning",
    "MINI_COMMUTE_EVENING_QUERY": "offline-fixture-evening",
}
SDK_BUNDLES = ("AMap", "AMapNavi", "AMapSearch", "AMapNaviKitPrivacy",
               "AMapFoundationKit-NO-IDFAPrivacy", "AMapSearchKitPrivacy", "MAMapKitPrivacy")


def generate(directory, *options):
    subprocess.run([sys.executable, "-I", str(HERE / "generate-project.py"), "--output", str(directory), *options],
                   check=True, stdout=subprocess.DEVNULL)


def build(directory, target, config, sdk, label):
    simulator = sdk == "iphonesimulator"
    platform = "iOS Simulator" if simulator else "iOS"
    logs = directory.parent / f"{label}.log"
    env = {key: value for key, value in os.environ.items() if key not in {*FIXTURE, "XCODE_XCCONFIG_FILE"}}
    with logs.open("wb") as log:
        result = subprocess.run([
            "xcodebuild", "-project", str(directory / f"{target}.xcodeproj"), "-scheme", target,
            "-configuration", config, "-sdk", sdk, "-destination", f"generic/platform={platform}",
            "-derivedDataPath", str(directory / "DerivedData"), "-disableAutomaticPackageResolution",
            "-skipPackageUpdates", "-jobs", "2", "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO",
            "ARCHS=arm64", "build",
        ], stdout=log, stderr=subprocess.STDOUT, env=env)
    if result.returncode:
        raise RuntimeError(f"{label} failed. Compiler diagnostics are in {logs}.")
    return directory / "DerivedData/Build/Products" / f"{config}-{sdk}" / f"{target}.app"


def require(condition, label):
    if not condition:
        raise RuntimeError(f"App bundle check failed for {label}.")


def check(app, identity, platform, inputs, sdk=False):
    info = plistlib.loads((app / "Info.plist").read_bytes())
    source = plistlib.loads(APP_INFO.read_bytes())
    require(info.get("CFBundleIdentifier") == identity, "bundle identity")
    for field in ("CFBundleShortVersionString", "CFBundleVersion", "UIAppFonts", "UISupportedInterfaceOrientations",
                  "UIApplicationSceneManifest", "NSBluetoothAlwaysUsageDescription"):
        require(info.get(field) == source[field], field)
    require({key: info[key] for key in FIXTURE if key in info} == inputs, "Debug-only inputs")
    require(("NSLocationWhenInUseUsageDescription" in info) == sdk, "location disclosure")
    require(all((app / name).is_dir() for name in ("Fonts", "Video", "VideoPortrait")), "cockpit resources")
    require(not (app / "Pure").exists() and not list(app.rglob("*.xcconfig")), "excluded resources")
    require(all((app / f"{name}.bundle").is_dir() == sdk for name in SDK_BUNDLES), "SDK resources")
    require((app / "PrivacyInfo.xcprivacy").is_file(), "app privacy manifest")
    if sdk:
        require(all(list((app / f"{name}.bundle").rglob("PrivacyInfo.xcprivacy")) for name in SDK_BUNDLES[3:]),
                "SDK privacy manifests")
    binary = app / info["CFBundleExecutable"]
    arch = subprocess.check_output(["xcrun", "lipo", "-archs", str(binary)], text=True).split()
    build_info = subprocess.check_output(["xcrun", "vtool", "-show-build", str(binary)], text=True)
    require(arch == ["arm64"] and any(line.strip() == f"platform {platform}" for line in build_info.splitlines()),
            "arm64 platform")
    symbols = subprocess.check_output(["xcrun", "nm", "-gU", str(binary)], text=True)
    sdk_symbols = ("AMapNaviDriveManager", "AMapSearchAPI", "AMapServices", "MAMapView")
    require(all((f"_OBJC_CLASS_$_{symbol}" in symbols) == sdk for symbol in sdk_symbols), "static SDK link")
    if not inputs:
        executable = binary.read_bytes()
        require(all(value.encode() not in executable for value in FIXTURE.values()), "fixture isolation")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk-root", type=Path, help="Verified official AMap SDK directory")
    args = parser.parse_args()
    os.umask(0o077)
    output = Path(tempfile.mkdtemp(prefix="mini-nav-verify-"))
    print(f"Private synthetic build directory: {output}", flush=True)
    try:
        if args.sdk_root:
            device = output / "device"
            generate(device, "--sdk-root", str(args.sdk_root.expanduser().resolve()))
            target = "MiniIntegratedNavigation"
            identity = "local.mini.navigationlab"
            unsigned = build(device, target, "Debug", "iphoneos", "device-no-key")
            check(unsigned, identity, "IOS", dict.fromkeys(FIXTURE, ""), sdk=True)
            print("Device Debug without Key: passed", flush=True)
            local = device / "LocalOnly"
            local.mkdir()
            (local / "Personal.xcconfig").write_text("".join(f"{name} = {value}\n" for name, value in FIXTURE.items()),
                                                     encoding="utf-8")
            debug = build(device, target, "Debug", "iphoneos", "device-synthetic")
            check(debug, identity, "IOS", FIXTURE, sdk=True)
            print("Device Debug with synthetic LocalOnly inputs: passed", flush=True)
            release = build(device, target, "Release", "iphoneos", "device-release")
            check(release, identity, "IOS", {}, sdk=True)
            print("Device Release with populated Debug-only LocalOnly: passed", flush=True)
        baseline = output / "baseline"
        generate(baseline)
        app = build(baseline, "MiniCockpitBaseline", "Debug", "iphonesimulator", "baseline")
        check(app, "com.jake.drivemetal", "IOSSIMULATOR", {})
        print("SDK-free arm64 simulator baseline: passed", flush=True)
        qa = output / "qa"
        generate(qa, "--qa-fixture")
        app = build(qa, "MiniNavigationQA", "Debug", "iphonesimulator", "qa")
        check(app, "local.mini.navigationqa", "IOSSIMULATOR", {})
        print("Isolated arm64 simulator QA: passed", flush=True)
    except (RuntimeError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
