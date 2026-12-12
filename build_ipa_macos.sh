#!/usr/bin/env bash
set -euo pipefail

echo "=== Dong goi Garena Card Checker thanh file .ipa (chay tren macOS co Xcode) ==="
flutter pub get
flutter build ios --release --no-codesign

rm -rf build/ios/ipa_payload GarenaCardChecker_v2.4.ipa
mkdir -p build/ios/ipa_payload/Payload
cp -R build/ios/iphoneos/Runner.app build/ios/ipa_payload/Payload/Runner.app
(cd build/ios/ipa_payload && zip -qry ../../../GarenaCardChecker_v2.4.ipa Payload)

echo "Xong! File iOS IPA nam tai: $(pwd)/GarenaCardChecker_v2.4.ipa"
echo "Cai lên iPhone bang Sideloadly (Windows/macOS), AltStore hoac TrollStore."
