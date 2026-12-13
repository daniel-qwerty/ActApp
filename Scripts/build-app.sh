#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-module-cache"
whisper="$PWD/.build/whisper/bundle"
if [[ ! -x "$whisper/whisper-cli" || ! -f "$whisper/ggml-base-q5_1.bin" || ! -f "$whisper/whisper-cpp-LICENSE.txt" ]]; then
    ./Scripts/prepare-whisper.sh
fi
swift build --disable-sandbox --manifest-cache local -c release
binary="$(swift build --disable-sandbox --manifest-cache local -c release --show-bin-path)/Acta"
app="$PWD/dist/Acta.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -f "$binary" "$app/Contents/MacOS/Acta"
cp -f "$whisper/whisper-cli" "$app/Contents/MacOS/whisper-cli"
cp -f "$whisper/ggml-base-q5_1.bin" "$whisper/whisper-cpp-LICENSE.txt" "$app/Contents/Resources/"
cp -f Scripts/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app/Contents/MacOS/whisper-cli"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
printf '%s\n' "$app"
