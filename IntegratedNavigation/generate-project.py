#!/usr/bin/env python3
"""Generate an isolated cockpit Xcode project from the production app sources."""

import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
PRIVATE_FIELDS = ("MINI_AMAP_IOS_KEY", "MINI_COMMUTE_MORNING_QUERY", "MINI_COMMUTE_EVENING_QUERY")
SDK_FRAMEWORKS = ("AMapFoundationKit", "AMapSearchKit", "AMapNaviKit")
SDK_RESOURCES = (
    "AMapNaviKit.framework/AMap.bundle",
    "AMapNaviKit.framework/AMapNavi.bundle",
    "AMapSearchKit.framework/AMapSearch.bundle",
    "AMapNaviKitPrivacy.bundle",
    "AMapFoundationKit-NO-IDFAPrivacy.bundle",
    "AMapSearchKitPrivacy.bundle",
    "MAMapKitPrivacy.bundle",
)
APPLE_DEPENDENCIES = (
    "CoreMotion.framework", "CoreLocation.framework", "GLKit.framework", "SystemConfiguration.framework",
    "CoreTelephony.framework", "CoreServices.framework", "CallKit.framework", "Security.framework",
    "AVFoundation.framework", "AudioToolbox.framework", "WebKit.framework", "libiconv.tbd", "libz.tbd",
)


def require_sdk(root):
    paths = [root / path for path in SDK_RESOURCES]
    paths.extend(root / f"{name}.framework" / name for name in SDK_FRAMEWORKS)
    missing = [path.relative_to(root).as_posix() for path in paths if not path.exists()]
    if missing:
        raise ValueError(f"Incomplete verified AMap SDK directory ({', '.join(missing)}).")


def project_spec(sdk_root, qa):
    name = "MiniIntegratedNavigation" if sdk_root else "MiniNavigationQA" if qa else "MiniCockpitBaseline"
    identity = "local.mini.navigationlab" if sdk_root else "local.mini.navigationqa" if qa else "com.jake.drivemetal"
    platforms = "iphoneos" if sdk_root else "iphonesimulator" if qa else "iphoneos iphonesimulator"
    sources = [
        {"path": str(ROOT / "App"), "excludes": ["Info.plist", "PrivacyInfo.xcprivacy"]},
        {"path": str(HERE / "Config/PrivacyInfo.xcprivacy"), "buildPhase": "resources"},
    ]
    sources.extend({"path": str(ROOT / "BundledAssets" / name), "type": "folder", "buildPhase": "resources"}
                   for name in ("Fonts", "Video", "VideoPortrait"))
    packages = {"JakeCore": {"path": str(ROOT / "Core")}}
    dependencies = [{"package": "JakeCore", "product": "JakeCore"}]
    settings = {
        "PRODUCT_BUNDLE_IDENTIFIER": identity,
        "INFOPLIST_FILE": "Config/Info.plist",
        "GENERATE_INFOPLIST_FILE": "NO",
        "TARGETED_DEVICE_FAMILY": "1",
        "SUPPORTED_PLATFORMS": platforms,
        "SUPPORTS_MACCATALYST": "NO",
        "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD": "NO",
        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
        "CODE_SIGN_STYLE": "Automatic",
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"],
    }
    configs = {"Debug": {"SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG"}}
    target = {"type": "application", "platform": "iOS", "sources": sources, "dependencies": dependencies,
              "settings": {"base": settings, "configs": configs}}
    if sdk_root or qa:
        packages["IntegratedNavigation"] = {"path": str(HERE)}
        dependencies.append({"package": "IntegratedNavigation", "product": "NavigationLabCore"})
    if sdk_root:
        sources.extend([
            {"path": str(HERE / "Device/AMapProvider.swift")},
            {"path": str(HERE / "Bridge")},
            *({"path": str(sdk_root / path), "type": "file", "buildPhase": "resources"} for path in SDK_RESOURCES),
        ])
        settings.update({
            "SWIFT_OBJC_BRIDGING_HEADER": str(HERE / "Bridge/AMapBridge.h"),
            "FRAMEWORK_SEARCH_PATHS": ["$(inherited)", f'"{sdk_root}"'],
            "OTHER_LDFLAGS": ["$(inherited)", "-ObjC", "-lc++"],
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "AMAP_INTEGRATED",
        })
        configs["Debug"].update({
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "$(inherited) DEBUG AMAP_INTEGRATED",
            "INFOPLIST_FILE": "Config/DebugInfo.plist",
        })
        target["configFiles"] = {"Debug": "Config/Debug.xcconfig"}
        dependencies.extend({"framework": str(sdk_root / f"{name}.framework"), "embed": False}
                            for name in SDK_FRAMEWORKS)
        dependencies.extend({"sdk": name} for name in APPLE_DEPENDENCIES)
    if qa:
        sources.append({"path": str(HERE / "Device/NavigationFixture.swift")})
        configs["Debug"]["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = "DEBUG NAVIGATION_QA_FIXTURE"
    return name, {
        "name": name,
        "options": {"deploymentTarget": {"iOS": "17.0"}, "minimumXcodeGenVersion": "2.46.0"},
        "configs": {"Debug": "debug", "Release": "release"},
        "settings": {"base": {
            "SWIFT_VERSION": "5.0", "SWIFT_STRICT_CONCURRENCY": "minimal", "CLANG_ENABLE_OBJC_ARC": "YES",
            "CLANG_ENABLE_MODULES": "YES", "ENABLE_DEBUG_DYLIB": "NO", "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
        }},
        "packages": packages,
        "targets": {name: target},
        "schemes": {name: {"build": {"targets": {name: "all"}}, "run": {"config": "Debug", "enableGPUFrameCaptureMode": "disabled"}}},
    }


def write_plists(output, sdk_root):
    with (ROOT / "App/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    # Private build inputs have exactly one insertion point below.
    for name in PRIVATE_FIELDS:
        info.pop(name, None)
    if sdk_root:
        info["NSLocationWhenInUseUsageDescription"] = "在驾驶舱内使用精确位置，规划和执行高德驾车导航。"
    with (output / "Info.plist").open("wb") as file:
        plistlib.dump(info, file, sort_keys=False)
    if sdk_root:
        debug_info = {**info, **{name: f"$({name})" for name in PRIVATE_FIELDS}}
        with (output / "DebugInfo.plist").open("wb") as file:
            plistlib.dump(debug_info, file, sort_keys=False)
        shutil.copyfile(HERE / "Config/Debug.xcconfig", output / "Debug.xcconfig")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path, help="Private directory for the generated project")
    kind = parser.add_mutually_exclusive_group()
    kind.add_argument("--sdk-root", type=Path, help="Verified official AMap SDK directory, used in place")
    kind.add_argument("--qa-fixture", action="store_true", help="Isolated simulator Debug app with synthetic guidance")
    args = parser.parse_args()
    output = args.output.expanduser().resolve()
    sdk_root = args.sdk_root.expanduser().resolve() if args.sdk_root else None
    if output.is_relative_to(ROOT) and not output.is_relative_to(HERE / "LocalOnly"):
        parser.error("Use a directory outside the repository or under IntegratedNavigation/LocalOnly.")
    if sdk_root:
        try:
            require_sdk(sdk_root)
        except ValueError as error:
            parser.error(str(error))
    os.umask(0o077)
    config = output / "Config"
    config.mkdir(parents=True, exist_ok=True)
    write_plists(config, sdk_root)
    name, spec = project_spec(sdk_root, args.qa_fixture)
    spec_path = output / f"{name}.json"
    spec_path.write_text(json.dumps(spec, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    subprocess.run(["xcodegen", "generate", "--no-env", "--spec", str(spec_path), "--project", str(output)], check=True)


if __name__ == "__main__":
    main()
