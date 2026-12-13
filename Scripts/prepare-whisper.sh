#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

whisper_version=1.9.6
cmake_version=4.2.0
model_sha=a3733eda680ef76256db5fc5dd9de8629e62c5e7
work="$PWD/.build/whisper"
downloads="$work/.downloads"
source_dir="$work/whisper.cpp-$whisper_version"
output="$work/bundle"
mkdir -p "$downloads" "$output"

download() {
    if [[ ! -s "$2" ]]; then
        curl --fail --location --silent --show-error --retry 2 --output "$2.part" "$1"
        mv "$2.part" "$2"
    fi
}

download "https://codeload.github.com/ggml-org/whisper.cpp/tar.gz/refs/tags/v$whisper_version" "$downloads/whisper.tar.gz"
download "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base-q5_1.bin" "$downloads/model.bin"
printf '%s  %s\n' "$model_sha" "$downloads/model.bin" | shasum -a 1 -c -
if [[ ! -f "$source_dir/CMakeLists.txt" ]]; then
    tar -xzf "$downloads/whisper.tar.gz" -C "$work"
fi

if command -v cmake >/dev/null; then
    cmake_bin="$(command -v cmake)"
else
    cmake_bin="$work/cmake-$cmake_version-macos-universal/CMake.app/Contents/bin/cmake"
    if [[ ! -x "$cmake_bin" ]]; then
        download "https://github.com/Kitware/CMake/releases/download/v$cmake_version/cmake-$cmake_version-macos-universal.tar.gz" "$downloads/cmake.tar.gz"
        tar -xzf "$downloads/cmake.tar.gz" -C "$work"
    fi
fi

"$cmake_bin" -S "$source_dir" -B "$work/build" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 -DBUILD_SHARED_LIBS=OFF \
    -DGGML_METAL=OFF -DGGML_NATIVE=OFF -DGGML_CCACHE=OFF -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF
"$cmake_bin" --build "$work/build" --config Release --target whisper-cli --parallel 6
install -m 755 "$work/build/bin/whisper-cli" "$output/whisper-cli"
install -m 644 "$downloads/model.bin" "$output/ggml-base-q5_1.bin"
install -m 644 "$source_dir/LICENSE" "$output/whisper-cpp-LICENSE.txt"
