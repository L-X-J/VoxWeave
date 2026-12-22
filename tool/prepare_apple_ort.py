#!/usr/bin/env python3
"""Prepare Microsoft's pinned ONNX Runtime iOS XCFramework for Apple builds."""

from __future__ import annotations

import argparse
import hashlib
import shutil
import subprocess
import tempfile
import urllib.request
from pathlib import Path
from zipfile import ZipFile

VERSION = '1.28.0'
PACKAGE_SHA256 = '769d1d3ea8ab6cd69f737c9dd4d4462aa4ad0ccfa106eaf506efc40d7bead5db'
FRAMEWORK_SHA256 = '0299c13fb655fe8a23ad752fa049f78d6b983d905b101ba125fd2ccd4b69304d'
FRAMEWORK_MEMBER = 'runtimes/ios/native/onnxruntime.xcframework.zip'
PACKAGE_URL = (
    'https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/'
    f'{VERSION}/microsoft.ml.onnxruntime.{VERSION}.nupkg'
)
DESTINATION = (
    Path(__file__).resolve().parent.parent
    / 'packages/offline_asr_ort_apple/ios/offline_asr_ort_apple'
)


def verify(path: Path, expected: str) -> None:
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    if digest.hexdigest() != expected:
        raise ValueError(f'SHA-256 mismatch for {path.name}: {digest.hexdigest()}')


def prepare(local_package: Path | None) -> None:
    framework = DESTINATION / 'onnxruntime.xcframework'
    with tempfile.TemporaryDirectory(prefix='.ort-', dir=DESTINATION) as directory:
        temporary = Path(directory)
        package = local_package or temporary / 'onnxruntime.nupkg'
        if local_package is None:
            with urllib.request.urlopen(PACKAGE_URL, timeout=90) as response:
                with package.open('wb') as download:
                    shutil.copyfileobj(response, download)
        verify(package, PACKAGE_SHA256)

        framework_archive = temporary / 'onnxruntime.xcframework.zip'
        with ZipFile(package) as source:
            with source.open(FRAMEWORK_MEMBER) as archive:
                with framework_archive.open('wb') as file:
                    shutil.copyfileobj(archive, file)
            for source_name, target_name in (
                ('LICENSE', 'ONNX-Runtime-LICENSE.txt'),
                ('ThirdPartyNotices.txt', 'ONNX-Runtime-ThirdPartyNotices.txt'),
            ):
                (temporary / target_name).write_bytes(source.read(source_name))
        verify(framework_archive, FRAMEWORK_SHA256)

        # Use unzip to preserve the framework symlinks for Mac Catalyst.
        subprocess.run(['unzip', '-q', str(framework_archive), '-d', directory], check=True)
        extracted = temporary / framework.name
        if not (extracted / 'Info.plist').is_file():
            raise ValueError('The package did not contain the iOS XCFramework.')
        if framework.exists():
            framework.rename(temporary / 'previous-framework')
        extracted.rename(framework)
        for name in ('ONNX-Runtime-LICENSE.txt', 'ONNX-Runtime-ThirdPartyNotices.txt'):
            (temporary / name).replace(DESTINATION / name)
    print(f'Prepared ONNX Runtime {VERSION} at {framework}')


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--package', type=Path, help='Use a previously downloaded NuGet package.')
    prepare(parser.parse_args().package)


if __name__ == '__main__':
    main()
