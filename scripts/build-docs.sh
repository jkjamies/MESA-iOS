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
# Builds static-hosted DocC API documentation for MESA's libraries using
# Xcode's built-in `xcodebuild docbuild` and `xcrun docc` tools (requiring no
# extra package dependencies in Package.swift).
#
# Usage:
#   scripts/build-docs.sh [output_dir] [hosting_base_path]
#
# Defaults:
#   output_dir:        .build/docs
#   hosting_base_path: MESA-iOS

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${1:-$REPO_ROOT/.build/docs}"
HOSTING_BASE_PATH="${2:-MESA-iOS}"
SCHEMES=("Trapezio" "TrapezioNavigation" "Strata" "TrapezioTest")

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

ARCHIVES=()

for scheme in "${SCHEMES[@]}"; do
  echo "==> Building DocC archive for $scheme"
  (
    cd "$REPO_ROOT"
    xcodebuild docbuild \
      -scheme "$scheme" \
      -destination 'generic/platform=iOS' \
      -derivedDataPath "$STAGE_DIR/DerivedData" \
      -quiet
  )

  archive="$(find "$STAGE_DIR/DerivedData/Build/Products" -name "$scheme.doccarchive" -type d | head -n 1 || true)"
  if [ -z "$archive" ]; then
    echo "error: $scheme.doccarchive not found under $STAGE_DIR/DerivedData/Build/Products" >&2
    find "$STAGE_DIR/DerivedData/Build/Products" -maxdepth 3 >&2 || true
    exit 1
  fi
  ARCHIVES+=("$archive")
done

echo "==> Merging ${#ARCHIVES[@]} DocC archives"
MERGED_ARCHIVE="$STAGE_DIR/MESA.doccarchive"
xcrun docc merge \
  "${ARCHIVES[@]}" \
  --output-path "$MERGED_ARCHIVE"

echo "==> Transforming merged archive for static hosting (base path: /$HOSTING_BASE_PATH)"
xcrun docc process-archive transform-for-static-hosting \
  "$MERGED_ARCHIVE" \
  --output-path "$OUT_DIR" \
  --hosting-base-path "$HOSTING_BASE_PATH"

# Verify each library's documentation landing page was emitted.
for scheme in "${SCHEMES[@]}"; do
  lower="$(printf '%s' "$scheme" | tr '[:upper:]' '[:lower:]')"
  if [ ! -f "$OUT_DIR/documentation/$lower/index.html" ]; then
    echo "error: missing generated docs page: $OUT_DIR/documentation/$lower/index.html" >&2
    find "$OUT_DIR/documentation" -maxdepth 3 >&2 || true
    exit 1
  fi
done

# Ensure GitHub Pages serves DocC assets without Jekyll filtering.
touch "$OUT_DIR/.nojekyll"

# Provide a clean landing hub at the site root linking directly to each library.
cat > "$OUT_DIR/index.html" <<'HTML'
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>MESA-iOS API Documentation</title>
  <style>
    :root {
      color-scheme: light dark;
      --bg: #ffffff;
      --surface: #f5f5f7;
      --border: #d2d2d7;
      --text: #1d1d1f;
      --muted: #6e6e73;
      --accent: #0066cc;
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --bg: #111113;
        --surface: #1c1c1f;
        --border: #2e2e32;
        --text: #f5f5f7;
        --muted: #a1a1a6;
        --accent: #4da3ff;
      }
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", Roboto, sans-serif;
      background: var(--bg);
      color: var(--text);
      line-height: 1.5;
    }
    main {
      max-width: 820px;
      margin: 0 auto;
      padding: 4rem 1.5rem;
    }
    h1 {
      font-size: 2.25rem;
      margin: 0 0 0.5rem;
      letter-spacing: -0.02em;
    }
    p.lead {
      color: var(--muted);
      margin: 0 0 2.5rem;
      font-size: 1.05rem;
    }
    .grid {
      display: grid;
      grid-template-columns: repeat(auto-fit, minmax(260px, 1fr));
      gap: 1rem;
    }
    a.card {
      display: block;
      padding: 1.25rem 1.4rem;
      border-radius: 12px;
      background: var(--surface);
      border: 1px solid var(--border);
      text-decoration: none;
      color: inherit;
      transition: border-color 0.15s ease, transform 0.15s ease;
    }
    a.card:hover {
      border-color: var(--accent);
      transform: translateY(-2px);
    }
    .card h2 {
      margin: 0 0 0.35rem;
      font-size: 1.15rem;
      color: var(--accent);
    }
    .card p {
      margin: 0;
      font-size: 0.92rem;
      color: var(--muted);
    }
    footer {
      margin-top: 3rem;
      font-size: 0.85rem;
      color: var(--muted);
    }
    footer a { color: var(--accent); }
  </style>
</head>
<body>
  <main>
    <h1>MESA-iOS API Reference</h1>
    <p class="lead">Generated Swift DocC documentation for the MESA-iOS Swift packages.</p>
    <div class="grid">
      <a class="card" href="documentation/trapezio/">
        <h2>Trapezio</h2>
        <p>Core MVI/UDF architecture: stores, state, events, lifecycle, task cancellation, and messaging.</p>
      </a>
      <a class="card" href="documentation/trapezionavigation/">
        <h2>TrapezioNavigation</h2>
        <p>Type-safe NavigationStack host, screen registry, navigator, and entry-scoped navigation results.</p>
      </a>
      <a class="card" href="documentation/strata/">
        <h2>Strata</h2>
        <p>Clean Architecture interactors, reactive subject streams, typed results, and concurrency primitives.</p>
      </a>
      <a class="card" href="documentation/trapeziotest/">
        <h2>TrapezioTest</h2>
        <p>Testing utilities: FakeTrapezioNavigator, TestEventSink, and TrapezioStore test harnesses.</p>
      </a>
    </div>
    <footer>
      Source on <a href="https://github.com/jkjamies/MESA-iOS">GitHub</a> · Apache 2.0 License
    </footer>
  </main>
</body>
</html>
HTML

echo "==> Documentation ready at $OUT_DIR"
