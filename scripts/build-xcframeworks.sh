#!/usr/bin/env bash
#
# Copyright 2026 Jason Jamieson
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# Builds distributable XCFramework archives (iOS device + iOS Simulator) for
# MESA's libraries from the root Swift package without forcing dynamic linking
# on source-based SwiftPM consumers.
#
# Usage:
#   scripts/build-xcframeworks.sh [output_dir] [scheme...]
#
# Defaults:
#   output_dir: .build/xcframeworks
#   schemes:    Trapezio TrapezioNavigation Strata

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${1:-$REPO_ROOT/.build/xcframeworks}"
shift || true

if [ "$#" -gt 0 ]; then
  SCHEMES=("$@")
else
  SCHEMES=("Trapezio" "TrapezioNavigation" "Strata")
fi

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

ln -s "$REPO_ROOT/MESA" "$STAGE_DIR/MESA"

# Stage a copy of Package.swift with dynamic library products so xcodebuild
# archive emits standalone .framework bundles and cross-module dependencies
# (such as TrapezioNavigation -> Trapezio) link dynamically rather than
# duplicating symbols.
python3 - "$REPO_ROOT/Package.swift" "$STAGE_DIR/Package.swift" <<'PY'
import re
import sys

src, dst = sys.argv[1], sys.argv[2]
text = open(src, encoding="utf-8").read()
updated, count = re.subn(
    r'(\.library\(\s*name:\s*"[^"]+",\s*)(targets:)',
    r'\1type: .dynamic,\n            \2',
    text,
)
if count < 3:
    sys.exit(f"error: expected at least 3 .library products in {src}, rewrote {count}")
with open(dst, "w", encoding="utf-8") as fh:
    fh.write(updated)
PY

mkdir -p "$STAGE_DIR/archives" "$STAGE_DIR/xcframeworks"

find_framework() {
  local archive_path="$1"
  local scheme="$2"
  local sdk="$3"

  local fw
  fw="$(find "$archive_path/Products" -name "$scheme.framework" -type d | head -n 1 || true)"
  if [ -z "$fw" ]; then
    echo "error: $scheme.framework not found in $archive_path/Products:" >&2
    find "$archive_path/Products" -maxdepth 5 >&2 || true
    return 1
  fi

  # Xcode's SwiftPM archive step occasionally places the generated .swiftmodule
  # in ArchiveIntermediates rather than inside the framework's Modules directory.
  if [ ! -d "$fw/Modules/$scheme.swiftmodule" ]; then
    local swiftmodule
    swiftmodule="$(find "$STAGE_DIR/DerivedData" -path "*Release-$sdk/$scheme.swiftmodule" -type d | head -n 1 || true)"
    if [ -n "$swiftmodule" ]; then
      mkdir -p "$fw/Modules"
      cp -R "$swiftmodule" "$fw/Modules/"
    fi
  fi

  echo "$fw"
}

for scheme in "${SCHEMES[@]}"; do
  echo "==> Archiving $scheme (iOS + iOS Simulator)"

  for platform in "iOS" "iOS Simulator"; do
    slug="${platform// /-}"
    (
      cd "$STAGE_DIR"
      xcodebuild archive \
        -scheme "$scheme" \
        -destination "generic/platform=$platform" \
        -archivePath "$STAGE_DIR/archives/$scheme-$slug.xcarchive" \
        -derivedDataPath "$STAGE_DIR/DerivedData" \
        -quiet \
        SKIP_INSTALL=NO \
        BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
        IPHONEOS_DEPLOYMENT_TARGET=17.0
    )
  done

  ios_fw="$(find_framework "$STAGE_DIR/archives/$scheme-iOS.xcarchive" "$scheme" "iphoneos")"
  sim_fw="$(find_framework "$STAGE_DIR/archives/$scheme-iOS-Simulator.xcarchive" "$scheme" "iphonesimulator")"

  xcfw="$STAGE_DIR/xcframeworks/$scheme.xcframework"
  rm -rf "$xcfw"

  echo "==> Packaging $scheme.xcframework"
  xcodebuild -create-xcframework \
    -framework "$ios_fw" \
    -framework "$sim_fw" \
    -output "$xcfw"

  # Verify the archive has an Info.plist and module interfaces for binary stability.
  if [ ! -f "$xcfw/Info.plist" ]; then
    echo "error: $scheme.xcframework is missing Info.plist" >&2
    exit 1
  fi
  if [ -z "$(find "$xcfw" -name '*.swiftinterface' | head -n 1)" ]; then
    echo "error: $scheme.xcframework contains no .swiftinterface files" >&2
    find "$xcfw" -maxdepth 5 >&2
    exit 1
  fi

  rm -f "$OUT_DIR/$scheme.xcframework.zip"
  (
    cd "$STAGE_DIR/xcframeworks"
    zip -qry "$OUT_DIR/$scheme.xcframework.zip" "$scheme.xcframework"
  )
  echo "==> Built $OUT_DIR/$scheme.xcframework.zip"
done
