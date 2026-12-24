#!/bin/zsh
# Needs only the Xcode Command Line Tools (xcode-select --install).
cd "$(dirname "$0")"
xcrun swiftc --version >/dev/null 2>&1 || export DEVELOPER_DIR=/Library/Developer/CommandLineTools   # if Xcode is installed but not set up yet, use the Command Line Tools
pids=()
swiftc -O -swift-version 5 -suppress-warnings galaxy.swift -o galaxy & pids+=$!
swiftc -O -swift-version 5 -suppress-warnings main.swift -o silver & pids+=$!
swiftc -O -swift-version 5 -suppress-warnings trim.swift -o trim & pids+=$!
for p in $pids; do wait $p || { echo "build failed"; exit 1; }; done
echo "built: galaxy silver trim"
