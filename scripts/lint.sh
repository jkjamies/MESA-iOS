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
# Runs swift-format and SwiftLint across the repository.
#
#   scripts/lint.sh           # verify formatting and static analysis (CI mode)
#   scripts/lint.sh --format  # auto-format all Swift files in place

set -euo pipefail

cd "$(dirname "$0")/.."

TARGETS=(
  "MESA/Sources"
  "MESA/Tests"
  "Counter/Counter"
  "Counter/CounterTests"
  "Counter/CounterUITests"
)

if [ "${1:-}" = "--format" ]; then
  swift format format --in-place --recursive --parallel --configuration .swift-format "${TARGETS[@]}"
  exit 0
fi

status=0

echo "==> Running swift format lint --strict"
if ! swift format lint --strict --recursive --parallel --configuration .swift-format "${TARGETS[@]}"; then
  status=1
fi

echo "==> Running swiftlint lint --strict (sources)"
if ! command -v swiftlint >/dev/null 2>&1; then
  echo "error: swiftlint not found. Install with: brew install swiftlint" >&2
  exit 1
fi
if ! swiftlint lint --strict --config .swiftlint.yml; then
  status=1
fi

echo "==> Running swiftlint lint --strict (tests)"
if ! swiftlint lint --strict --config .swiftlint-tests.yml; then
  status=1
fi

exit "$status"
