#!/usr/bin/env python3
"""Import the three exact original art masters from a ZIP or source directory."""
import argparse
import hashlib
from pathlib import Path
import zipfile

from check_assets import MASTERS, ROOT, check_sources, require


def read_zip(path):
    sources = {}
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        for rel in MASTERS:
            matches = [name for name in names if name == rel or name.endswith('/' + rel)]
            require(len(matches) == 1, f'{rel}: expected one entry in archive, got {len(matches)}')
            info = archive.getinfo(matches[0])
            require(info.file_size <= 10 * 1024 * 1024, f'Unexpected master size: {rel}')
            sources[rel] = archive.read(info)
    return sources


def read_folder(path):
    sources = {}
    for rel in MASTERS:
        candidates = [path / rel, path / Path(rel).name]
        source = next((candidate for candidate in candidates if candidate.is_file()), None)
        require(source is not None, f'Missing {rel} in {path}')
        sources[rel] = source.read_bytes()
    return sources


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive_or_folder', type=Path)
    parser.add_argument('--sources-only', action='store_true', help=argparse.SUPPRESS)
    path = parser.parse_args().archive_or_folder
    try:
        sources = read_folder(path) if path.is_dir() else read_zip(path)
        for rel, data in sources.items():
            require(hashlib.sha256(data).hexdigest() == MASTERS[rel][0], f'{rel}: refusing unapproved master contents')
        for rel, data in sources.items():
            destination = ROOT / rel
            if not destination.is_file() or destination.read_bytes() != data:
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_bytes(data)
                print('IMPORTED', rel, len(data), 'bytes')
        check_sources()
    except (ImportError, OSError, RuntimeError, ValueError, zipfile.BadZipFile) as error:
        parser.exit(1, f'Art import failed: {error}\n')
    print('ART MASTER IMPORT COMPLETE')


if __name__ == '__main__':
    main()
