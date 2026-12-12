# Verify Hot Load 1.0.0

Check out v1.0.0 first. For local 1.0.0 archives, run ./Tools/verify_release.sh with the directory containing both ZIPs. Public download and attestation steps apply after publication. Both apps are signed by **HORIZN INC**, Team ID `K5K2SPTZVV`, and notarized by Apple. Both contain an app named Hot Load. Choose Standard unless you specifically want to try [experimental fan control](Thermals.md).

## Check the publisher on your Mac

Extract the ZIP in Finder. In Terminal, switch to the folder containing the extracted app and run these commands before opening it.

```sh
app="Hot Load.app"
codesign --verify --deep --strict --verbose=2 "$app"
codesign -dv --verbose=4 "$app"
spctl --assess --type execute --verbose=4 "$app"
ls -1 "$app/Contents/MacOS"
```

Look for `Developer ID Application: HORIZN INC (K5K2SPTZVV)`, an accepted Gatekeeper assessment and `source=Notarized Developer ID`. Standard contains only `GPUCoordinator` in that directory. Fan Boost includes `GPUFanBoost` as well. If you have Xcode command line tools, `xcrun stapler validate "Hot Load.app"` also checks the attached ticket. Neither edition should ask for administrator access at launch. Do not bypass Gatekeeper or remove quarantine.

Apple notarization is a software distribution check. It does not establish that hardware fan control has been tested or that your model is supported. [Report discrepancies privately](https://github.com/dgruhin-hrizn/Hot-Load/security/advisories/new).

## Check the archives and source

The app ZIPs are signed builds packaged outside GitHub. The [tagged checksums](https://github.com/dgruhin-hrizn/Hot-Load/blob/v1.0.0/Docs/SignedDownloads.sha256) pin those exact ZIPs. Compare the output of `shasum -a 256` on your ZIP with its entry. A matching hash alone cannot verify publisher identity.

The [tag workflow](../.github/workflows/release.yml) packages the tagged **source** and a **checksum manifest** containing both app hashes and the source hash. GitHub attests those two files. The workflow does not have the Apple signing key or build the signed binaries. The [post-release job](../.github/workflows/verify-downloads.yml) downloads the published apps to a GitHub-hosted Mac and checks them without launching either one.

For all files, use an empty directory and a current authenticated [GitHub CLI](https://cli.github.com/). The coordinator itself requires no GitHub account.

```sh
set -e
repo=dgruhin-hrizn/Hot-Load
v=1.0.0
gh release download "v$v" --repo "$repo" --pattern "Hot-Load-$v-*"
for file in "Hot-Load-$v-source.zip" "Hot-Load-$v-SHA256SUMS.txt"; do
  gh attestation verify "$file" --repo "$repo" \
    --signer-workflow "$repo/.github/workflows/release.yml" \
    --source-ref "refs/tags/v$v" --deny-self-hosted-runners
done
shasum -a 256 -c "Hot-Load-$v-SHA256SUMS.txt"
```

For version 0.3.4, use the [verification instructions from that release](https://github.com/dgruhin-hrizn/Hot-Load/blob/v0.3.4/Docs/Verification.md). Expect two verified attestations and three matching checksums. Use the named ZIP files. GitHub's generic source links have different archive contents. [Version 0.3.0](https://github.com/dgruhin-hrizn/Hot-Load/blob/v0.3.0/Docs/Verification.md) used a different process with an ad hoc app signature.

## Build and inspect locally

On Apple Silicon with macOS 14 or later, extract the verified source ZIP. Review [build.sh](../build.sh), [the icon generator](../Tools/Icon.swift) and the checks before executing them. With Xcode command line tools and Python 3, run the following from the extracted source folder.

```sh
./build.sh
python3 Tools/check_bundle.py
```

With the checkout for the matching release tag and both downloads saved in the parent folder, run `./Tools/verify_release.sh ..`. It verifies file hashes before extraction, then checks the resource inventory, executable identifiers, architecture, signing certificate, hardened runtime, secure timestamps, notarization tickets and Gatekeeper. Fan Boost also has a pinned digest for its nested helper.

Local builds default to ad hoc signatures. Build the separate fan variant with `./build.sh --with-fan-boost`. No third-party package download is needed for the app. The separate Rust SDK uses its [lockfile](../Adapters/Rust/Cargo.lock) when tested with Cargo. Toolchain differences and signature timestamps can change binaries. There is no bit-for-bit reproducibility claim.

## Maintainer signing process

Use a trusted local signing Mac and a reviewed checkout. Never commit a private key, password or notarization profile. Pass the public SHA-1 fingerprint from `security find-identity -v -p codesigning` as the certificate selector. The build requires an installed Developer ID Application identity and fails if it is missing.

```sh
./build.sh --developer-id "$IDENTITY"
./build.sh --developer-id "$IDENTITY" --with-fan-boost
```

The signed apps are in `build/signed/standard` and `build/signed/boost`. The helper is signed first. Re-signing it afterward invalidates its digest. Sign the app bundle last. Submit each archived app using Apple's [notarization tools](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). After both are accepted, staple and validate each ticket, re-archive, extract and check again. Record the two final ZIP digests in `Docs/SignedDownloads.sha256` before tagging. Use the verified source and manifest from the tag job when publishing. If the certificate rotates, update the public fingerprint in [the verification script](../Tools/verify_release.sh) and document the change.
