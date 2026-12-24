#!/bin/zsh
# Measures the real sky and writes the lists in measured/. You don't need this to make the video.
# It downloads about 6.5 GB of surveys into data/ and needs about 13 GB of space. Run it from the project folder: ./measure/measure.sh
set -e
cd "$(dirname "$0")/.."; mkdir -p build measured
xcrun swiftc --version >/dev/null 2>&1 || export DEVELOPER_DIR=/Library/Developer/CommandLineTools   # if Xcode is installed but not set up yet, use the Command Line Tools
clang++ -O3 -ffast-math -fno-finite-math-only -std=c++17 -fblocks measure/prep.cpp -lz -o build/prep
clang++ -O3 -ffast-math -fno-finite-math-only -std=c++17 -fblocks measure/shapes.cpp -o build/shapes
swiftc -O -swift-version 5 -suppress-warnings measure/light.swift -o build/light
python3 measure/fetch.py
# 1. The surveys as clean maps: starlight, stars, gas
build/prep sky; build/prep stars; build/prep counts; build/prep gas
# 2. The galaxy model, then the dust that's needed in front of it to match the real sky
build/light lowres build/real-sky.rgb9e5; SECONDS_MAX=300 build/light fit; build/light dust
ROUNDS=15 ITERS=12 build/shapes build/dust.f32 8192 4096 1 880 2336 120000 0.05 measured/dust.txt build/weight.f32 build/dust-drawn.f32
build/light tint build/dust-drawn.f32
ROUNDS=11 ITERS=12 build/shapes build/tint.f32 8192 4096 3 880 2336 14000 0.09 measured/tint.txt build/weight2.f32
# 3. Nebulae, lit dust and Andromeda, and how many stars there are where
build/light gas build/real-gas.rg16f; ROUNDS=14 ITERS=14 build/shapes build/gas.f32 8192 4096 2 1024 2048 50000 0.05 measured/gas.txt
build/light glow build/lit.f32; WIDEST=1.5 ROUNDS=10 ITERS=20 build/shapes build/glow.f32 8192 4096 3 880 2336 1500 0.05 measured/glow.txt
WIDEST=20 ROUNDS=10 ITERS=20 build/shapes build/density.f32 1024 512 3 0 512 5000 0.4 measured/density.txt
