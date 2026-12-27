# Releasing Keira for Mac

[Prepare signed Mac release](../.github/workflows/release.yml) builds a notarized app for Apple silicon and macOS 26 or later. The workflow runs [script/release.sh](../script/release.sh) and can create a GitHub draft. A maintainer reviews and publishes that draft separately.

## Configure signing

Restrict the `distribution` environment to reviewed commits on `main`. Store the following values as environment secrets.

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_PASSWORD` | Base64-encoded, password-protected PKCS#12 export of a Developer ID Application certificate and private key, and its password. |
| `NOTARY_KEY_BASE64`, `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` | Base64-encoded App Store Connect API key file, key ID and issuer ID for [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). |
| `SPARKLE_PRIVATE_KEY` | Optional Ed25519 signing key for automatic updates. |

For automatic updates, run `"$(./script/lib/prepare_sparkle.sh)/bin/generate_keys"` on a trusted Mac and follow [Sparkle’s signing instructions](https://sparkle-project.org/documentation/publishing/). Store the public key in the environment variable `SPARKLE_PUBLIC_KEY`. Back up the private key securely. Subsequent releases must keep the same signing identity and provide a signed [update feed](https://github.com/declanhuggins/keira/releases/latest/download/appcast.xml).

## Prepare a draft

When the next version is ready, review the changes on `dev` and open a release pull request to `main`. After it merges, prepare the draft from the merged commit.

1. Check the intended commit on `main` against the [required checks](../.github/workflows/check.yml). Verify `./script/test.sh --full` on a physical Apple silicon Mac. GitHub-hosted Macs may lack working WebKit canvas readback or Metal features needed for [renderer tests](SCENE_RENDERER_COMPONENT.md). Confirm the editor and wallpaper sharing tests ran on the physical Mac.
2. Start **Prepare signed Mac release** from `main`. Enter an unused, increasing version such as `1.2.3`, without a leading `v`. The workflow rejects existing releases and drafts with the same version. Build numbers are 10000 × major + 100 × minor + patch + 10, up to version 999.99.99.
3. Select **Create a GitHub draft** to retain the artifacts. Leave it unchecked to test signing and notarization without creating a release. Select **Include Sparkle** if the app should support automatic updates.
4. Review the Actions summary for the commit and Apple submission ID. The signing job checks the stapled installer and app with Gatekeeper, verifies the archives and checks that `main` still points at the tested revision before creating a draft.

## Review the files

For version `1.2.3` the release tag is `v1.2.3` and the following files are attached.

- `Keira.dmg` contains the signed app, Swift scene renderer and screen saver. The signed app includes the separately notarized Lock Screen provider. Verify all three stapled tickets and test the first wallpaper selection in System Settings. Release builds omit the companion listener and pairing UI.
- `Keira-1.2.3-source.tar.gz` contains the corresponding [source](../script/lib/source_archive.py) and the [license notices](../LICENSING.md).
- `appcast.xml` and the versioned update ZIP are present only when Sparkle is enabled.
- `SHA256SUMS` covers the archives and any update feed. Verify the downloaded files with `shasum -a 256 -c SHA256SUMS`.

Check the draft’s target commit and version against the signed app and its source. Keep Workshop content, shared assets, and credentials out of the archives.

The installer workflow builds a Finder window with Keira and an Applications shortcut. It pins its disk image tools by SHA-256, signs and notarizes the image, then mounts it read-only to verify the bundled app. Keep the asset name `Keira.dmg` on every stable release so [GitHub Latest](https://github.com/declanhuggins/keira/releases/latest/download/Keira.dmg) always points to the current installer.

## Publish

Describe user-visible changes, migration steps and known compatibility gaps above the [generated notes](../.github/release.yml). Retain the installation instructions and the single hidden `keira-macos-signed-notarized` marker used to identify verified downloads.

After publication, check the [Mac download](https://keiraengine.com/download/), release notes and optional update feed. Compare the downloaded disk image with `SHA256SUMS`. Keep published archives and matching sources available. Ship fixes under a new version.
