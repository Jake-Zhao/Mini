#!/usr/bin/env python3
"""Check the generated application target, or inspect a built .app without running it."""
import argparse
import filecmp
import os
from pathlib import Path
import plistlib
import xml.etree.ElementTree as ET

from check_assets import APP_FONTS, COPIED_RESOURCES, ROOT, check_files, require

APP_NAME = 'JakeDriveMetal'
BUNDLE_ID = 'com.jake.drivemetal'
PROJECT = ROOT / f'{APP_NAME}.xcodeproj'
INFO_PLIST = 'App/Info.plist'
ORIENTATIONS = {
    'UIInterfaceOrientationPortrait',
    'UIInterfaceOrientationLandscapeLeft',
    'UIInterfaceOrientationLandscapeRight',
}


def check_members(actual, expected, label):
    actual_set = set(actual)
    require(actual_set == expected and len(actual) == len(expected),
            f'{label}: missing {sorted(expected - actual_set)}, unexpected {sorted(actual_set - expected)}, or duplicate entries')


def check_info(path, *, packaged=False):
    with path.open('rb') as file:
        info = plistlib.load(file)
    bundle_id = BUNDLE_ID if packaged else '$(PRODUCT_BUNDLE_IDENTIFIER)'
    executable = APP_NAME if packaged else '$(EXECUTABLE_NAME)'
    require(info.get('CFBundleIdentifier') == bundle_id and info.get('CFBundleExecutable') == executable
            and info.get('CFBundlePackageType') == 'APPL', f'{path}: incorrect app bundle identity or executable')
    require(info.get('LSRequiresIPhoneOS') is True and info.get('UIRequiresFullScreen') is True,
            f'{path}: the target must be a full-screen iPhone app')
    check_members(info.get('UISupportedInterfaceOrientations', []), ORIENTATIONS, f'{path} orientations')
    check_members(info.get('UIAppFonts', []), APP_FONTS, f'{path} UIAppFonts')
    bluetooth = info.get('NSBluetoothAlwaysUsageDescription', '')
    require(isinstance(bluetooth, str) and bluetooth.strip(), f'{path}: missing the Bluetooth permission description')
    return info


def check_project():
    from openstep_parser import OpenStepDecoder

    from make_project import check_current

    check_info(ROOT / INFO_PLIST)
    with (PROJECT / 'project.pbxproj').open(encoding='utf-8') as file:
        document = OpenStepDecoder.ParseFromFile(file)
    objects = document['objects']

    def object_with_type(identifier, isa):
        obj = objects[identifier]
        require(obj['isa'] == isa, f'{identifier}: expected {isa}, got {obj["isa"]}')
        return obj

    project = object_with_type(document['rootObject'], 'PBXProject')
    require(len(project['targets']) == 1, 'Expected a single application target')
    target_id = project['targets'][0]
    target = object_with_type(target_id, 'PBXNativeTarget')
    require(target['name'] == APP_NAME and target['productType'] == 'com.apple.product-type.application',
            'Expected the JakeDriveMetal iPhone application target')
    product = object_with_type(target['productReference'], 'PBXFileReference')
    require(product['path'] == f'{APP_NAME}.app' and product['sourceTree'] == 'BUILT_PRODUCTS_DIR',
            'The native target must produce JakeDriveMetal.app')
    require(len(project['packageReferences']) == 1 and len(target['packageProductDependencies']) == 1,
            'Expected the local JakeCore package and product')
    package_id = project['packageReferences'][0]
    package = object_with_type(package_id, 'XCLocalSwiftPackageReference')
    require(package['relativePath'] == 'Core' and (ROOT / 'Core/Package.swift').is_file(),
            'Missing local Core Swift package')
    dependency_id = target['packageProductDependencies'][0]
    dependency = object_with_type(dependency_id, 'XCSwiftPackageProductDependency')
    require(dependency['package'] == package_id and dependency['productName'] == 'JakeCore', 'Incorrect JakeCore dependency')

    phase_objects = [objects[key] for key in target['buildPhases']]
    check_members([phase['isa'] for phase in phase_objects],
                  {'PBXSourcesBuildPhase', 'PBXResourcesBuildPhase', 'PBXFrameworksBuildPhase'}, 'Application build phases')
    phase_files = {phase['isa']: [object_with_type(key, 'PBXBuildFile') for key in phase['files']]
                   for phase in phase_objects}
    check_members([item['productRef'] for item in phase_files['PBXFrameworksBuildPhase']], {dependency_id}, 'Link phase')
    main_group = object_with_type(project['mainGroup'], 'PBXGroup')
    group_ids = set(main_group['children'])

    def check_phase(isa, expected_types):
        paths = []
        for build_file in phase_files[isa]:
            file_id = build_file['fileRef']
            ref = object_with_type(file_id, 'PBXFileReference')
            path = ref['path']
            require(file_id in group_ids and ref['sourceTree'] == '<group>', f'{path}: incorrect project location')
            require(ref['lastKnownFileType'] == expected_types.get(path), f'{path}: unexpected file type or build phase')
            paths.append(path)
        check_members(paths, set(expected_types), isa)

    swift_sources = {path.relative_to(ROOT).as_posix(): 'sourcecode.swift' for path in (ROOT / 'App').rglob('*.swift')}
    require(f'App/{APP_NAME}App.swift' in swift_sources, 'Missing SwiftUI application entry point')
    check_phase('PBXSourcesBuildPhase', swift_sources)
    resource_types = {f'BundledAssets/{name}': 'folder' for name in COPIED_RESOURCES}
    resource_types['App/Assets.xcassets'] = 'folder.assetcatalog'
    check_phase('PBXResourcesBuildPhase', resource_types)
    require(all((ROOT / path).is_dir() for path in resource_types), 'Missing application resource folder')

    for obj, expected_settings in (
        (project, {'SDKROOT': 'iphoneos', 'IPHONEOS_DEPLOYMENT_TARGET': '17.0'}),
        (target, {'INFOPLIST_FILE': INFO_PLIST, 'GENERATE_INFOPLIST_FILE': 'NO', 'TARGETED_DEVICE_FAMILY': '1',
                  'PRODUCT_BUNDLE_IDENTIFIER': BUNDLE_ID, 'SUPPORTED_PLATFORMS': 'iphoneos iphonesimulator',
                  'ASSETCATALOG_COMPILER_APPICON_NAME': 'AppIcon'}),
    ):
        configs = object_with_type(obj['buildConfigurationList'], 'XCConfigurationList')
        settings = [object_with_type(key, 'XCBuildConfiguration') for key in configs['buildConfigurations']]
        check_members([config['name'] for config in settings], {'Debug', 'Release'}, 'Build configurations')
        for config in settings:
            build_settings = config['buildSettings']
            for key, value in expected_settings.items():
                require(build_settings.get(key) == value, f'{config["name"]}: expected {key}={value}')
            require(not any(key.startswith('MTL_') for key in build_settings), 'Stale Metal build settings')
            architecture_settings = {key: value for key, value in build_settings.items()
                                     if key.split('[', 1)[0] in {'ARCHS', 'EXCLUDED_ARCHS', 'ONLY_ACTIVE_ARCH', 'VALID_ARCHS'}}
            expected_arch = {'ONLY_ACTIVE_ARCH[sdk=iphonesimulator*]': 'YES'} if obj is target and config['name'] == 'Debug' else {}
            require(architecture_settings == expected_arch,
                    f'{config["name"]}: ONLY_ACTIVE_ARCH=YES must apply only to the app target on Debug simulator builds, without forcing any architecture')

    scheme = ET.parse(PROJECT / f'xcshareddata/xcschemes/{APP_NAME}.xcscheme')
    build = scheme.find('./BuildAction/BuildActionEntries/BuildActionEntry/BuildableReference')
    require(build is not None, 'Shared scheme is missing a BuildAction entry')
    for ref in scheme.iter('BuildableReference'):
        require(ref.get('BlueprintIdentifier') == target_id and ref.get('BuildableName') == f'{APP_NAME}.app'
                and ref.get('ReferencedContainer') == f'container:{APP_NAME}.xcodeproj', 'Shared scheme references a different target')
    check_current()
    print('PROJECT OK', len(swift_sources), 'Swift sources, linked JakeCore, iPhone plist, resources and deterministic scheme/project')


def check_bundle(bundle):
    require(bundle.is_dir() and bundle.suffix == '.app', f'Expected a built .app directory: {bundle}')
    info = check_info(bundle / 'Info.plist', packaged=True)
    executable = bundle / APP_NAME
    require(executable.is_file() and os.access(executable, os.X_OK), f'Missing built executable: {executable}')
    require(not (bundle / 'Resources').exists(), 'The flat iOS bundle contains a stray root Resources directory')
    require(not (bundle / 'Pure').exists(), 'Retired speed or gear bitmap glyphs were packaged')
    primary_icon = info.get('CFBundleIcons', {}).get('CFBundlePrimaryIcon', {})
    require(primary_icon.get('CFBundleIconName') == 'AppIcon'
            or any(name.startswith('AppIcon') for name in primary_icon.get('CFBundleIconFiles', [])),
            'Built Info.plist is missing the primary AppIcon declaration')
    compiled_icons = [bundle / 'Assets.car', *bundle.glob('AppIcon*.png')]
    require(any(path.is_file() and path.stat().st_size > 0 for path in compiled_icons), 'Missing built AppIcon resources')
    for folder, names in COPIED_RESOURCES.items():
        check_files(bundle / folder, names)
        for name in names:
            copied = bundle / folder / name
            source = ROOT / 'BundledAssets' / folder / name
            require(filecmp.cmp(copied, source, shallow=False), f'Incorrect bundle bytes for {folder}/{name}')
    print('BUNDLE OK root Info.plist, executable, AppIcon declaration and copied runtime files')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app-bundle', type=Path, help='Inspect the built .app files in place without running the app')
    args = parser.parse_args()
    try:
        if args.app_bundle is None:
            check_project()
        else:
            check_bundle(args.app_bundle)
    except (ImportError, IndexError, KeyError, OSError, SyntaxError, TypeError, ValueError, plistlib.InvalidFileException) as error:
        parser.exit(1, f'Project check failed: {error}\n')


if __name__ == '__main__':
    main()
