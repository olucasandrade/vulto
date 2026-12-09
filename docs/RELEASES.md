# Releasing Vulto

Stable releases support Apple silicon and Intel Macs running macOS 14 or newer. The builder runs on Apple silicon. Each public DMG contains a Developer ID-signed Vulto.app, an architecture-matched OpenCode binary, and an Applications shortcut. The release workflow notarizes and staples both DMGs before computing checksums.

## Configure release signing

Create a Developer ID Application certificate through the Apple Developer Program and export it with its private key as a password-protected .p12. Create an App Store Connect team API key for notarization. Configure these repository secrets before pushing a release tag.

| Secret | Value |
| --- | --- |
| DEVELOPER_ID_P12 | Base64-encoded certificate and private key export |
| DEVELOPER_ID_P12_PASSWORD | Password for the certificate export |
| APPLE_NOTARY_KEY | Base64-encoded App Store Connect team API private key (.p8) |
| APPLE_NOTARY_KEY_ID | App Store Connect key ID |
| APPLE_NOTARY_ISSUER | App Store Connect issuer ID |

For a signed local rehearsal, install the Developer ID identity in your Keychain and create a Keychain profile with xcrun notarytool store-credentials. Set VULTO_SIGNING_IDENTITY and VULTO_NOTARY_PROFILE before running the packager. Leaving both unset produces ad-hoc signed local DMGs.

## Publish a version

1. Land the release workflow, the website, and all app changes intended for the release on main. In the repository’s Pages settings, select **GitHub Actions** as the source. Visitors need read access to the release repository to download its assets. Public distribution requires public access to those assets.
2. Push a tag in the form `vMAJOR.MINOR.PATCH` at the commit to ship. Append a suffix such as `-beta.1` to publish a prerelease. Prereleases appear in the release history and keep the stable homepage downloads and cask intact. The **Release** workflow tests the packages, builds the pinned universal Ghostty framework, and produces a separate DMG for each architecture. It checks each executable’s architecture and signature, uploads both DMGs and SHA256SUMS to a draft, then publishes the GitHub Release with generated notes. To supply custom notes, prepare the corresponding draft or edit the published notes.
3. The workflow updates the latest stable release’s Homebrew version and checksums on main. The Actions token needs permission to push the cask update to that branch. A rerun uses the published checksums. For immutable releases, publish through the tag workflow so that all assets are attached before publication. Use a new tag for the first notarized release. Previously published downloads keep their original signatures.
4. The **Release website** workflow deploys the site from main with all published release records. A release edit, deletion, publication, site change, or manual run also refreshes Pages. Check the two homepage DMG downloads, the history entry, the checksums, and the link to GitHub. The site still links to ZIPs on releases that include them.
5. The public site at `https://vulto.sh` is a Vercel project (`vulto` in the `lucasandrads-projects` team) connected to this repository. The project root directory is the repository root, so the root `vercel.json` runs the install and build inside `website/` and publishes `website/dist`; `website/vercel.json` mirrors those settings for CLI deploys from `website/`. The Vercel build has no workflow-provided `VULTO_RELEASES_JSON`, so `fetch-releases.mjs` writes `website/releases.json` from the public GitHub Releases API and `vite.config.js` reads it as a fallback. Pushes to main redeploy the site, so the cask-update push from the Release workflow refreshes the downloads. The domain's DNS lives at Namecheap and points at Vercel.

To verify a downloaded disk image, compare its `shasum -a 256` output with the corresponding entry in SHA256SUMS. For Homebrew, tap this repository by URL, then install the architecture-aware cask.

```sh
brew tap olucasandrade/vulto https://github.com/olucasandrade/vulto.git
brew install --cask olucasandrade/vulto/vulto
```

## Local rehearsal

From an Apple silicon Mac with the development toolchain installed, run the following with a test version and an empty output directory. These commands build locally.

```sh
swift test
bash scripts/build-ghosttykit.sh --universal
bash scripts/package-release.sh v0.0.1 /tmp/vulto-release
(cd /tmp/vulto-release && shasum -a 256 -c SHA256SUMS)
```

Mount each DMG and copy Vulto.app to a separate directory. Check that the mounted image includes an Applications shortcut. Launch the Apple silicon build on Apple silicon and the Intel build on Intel or under Rosetta. Check the terminal opens, accepts a shell command, and shows its output. On a fresh macOS user account, open AI Chat and send a prompt to a free model on each build. Check that a reply arrives without installing OpenCode, signing in, or entering an API key. For notarized builds, validate the stapled tickets and open a browser-downloaded copy with Gatekeeper enabled.

The website reads an optional `VULTO_RELEASES_JSON` build input containing the flat GitHub Releases API array. Without it, the local site shows the pre-release state. Run `npm run test:releases` in website/ to check both states.
