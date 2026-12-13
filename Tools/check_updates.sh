#!/bin/bash
set -e
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
swiftc Sources/SignedUpdate.swift Tests/UpdateTests.swift -o build/test-update
read -r sha file <Docs/SignedDownloads.sha256
build/test-update "$1/$file" "$sha" "$version"
