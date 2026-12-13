#!/usr/bin/env python3
"""Verify that an APK's Dart AOT image carries the build's DSH_APP_VERSION.

`tooling/build-apk.sh` passes `--dart-define=DSH_APP_VERSION=<name>+<code>`;
AppInfo reads it as the current version. A build made outside the script leaves
the pubspec placeholder `1.4.0+1` in libapp.so, so release packaging must read
the real string back from the APK.
"""

import argparse
import sys
import zipfile


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk")
    parser.add_argument("expected", help="name+code, e.g. 1.4.0+12122038")
    args = parser.parse_args()
    want = args.expected.encode()
    with zipfile.ZipFile(args.apk) as archive:
        libs = [name for name in archive.namelist() if name.endswith("/libapp.so")]
        if not libs:
            print(f"{args.apk}: no lib/*/libapp.so", file=sys.stderr)
            return 1
        if not any(want in archive.read(name) for name in libs):
            print(f"{args.apk}: libapp.so does not contain {args.expected}; "
                  "build with tooling/build-apk.sh", file=sys.stderr)
            return 1
    print(f"app version stamped: {args.expected}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
