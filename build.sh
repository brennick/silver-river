#!/bin/zsh
# Needs only the Xcode Command Line Tools (xcode-select --install).
cd "$(dirname "$0")"
pids=()
clang++ -O3 -ffast-math -fno-finite-math-only -std=c++17 -fblocks prep.cpp -lz -o prep & pids+=$!
swiftc -O -swift-version 5 -suppress-warnings main.swift -o silver & pids+=$!
swiftc -O -swift-version 5 -suppress-warnings trim.swift -o trim & pids+=$!
for p in $pids; do wait $p || { echo "build failed"; exit 1; }; done
echo "built: prep silver trim"
