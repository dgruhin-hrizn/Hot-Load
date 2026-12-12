#!/bin/bash
set -e
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
swiftc Sources/SignedUpdate.swift Tests/UpdateTests.swift -o build/test-update
while read -r sha file; do
if [[ "$file" == *Boost* ]]; then build/test-update "$1/$file" "$sha" "$version" boost
else build/test-update "$1/$file" "$sha" "$version"; fi
done <Docs/SignedDownloads.sha256
