#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/Smoke/Sources/Smoke
cp Integration/Package.swift build/Smoke/
cp Integration/main.swift Integration/SyncScenarios.swift App/FileDirectory.swift build/Smoke/Sources/Smoke/
swift build --package-path build/Smoke
"${PYTHON:-python3}" Integration/run.py
if [ -n "${MOBILE:-}" ]; then
  cp "$MOBILE/test/fixtures/desktop_v2_vault.dart" build/
  config="$MOBILE/.dart_tool/package_config.json"
  "${DART:-dart}" --packages="$config" Integration/interop.dart make
  build/Smoke/.build/debug/Smoke interop
  "${DART:-dart}" --packages="$config" Integration/interop.dart verify
fi
