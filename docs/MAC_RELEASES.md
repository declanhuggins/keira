# Releasing Keira for Mac

[Prepare signed Mac release](../.github/workflows/release.yml) builds a notarized app for Apple silicon and macOS 26 or later. It can create a GitHub draft. A maintainer reviews and publishes that draft separately.

## Configure signing

Restrict the `distribution` environment to reviewed commits on `main`. Store the following values as environment secrets.

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_PASSWORD` | Base64-encoded, password-protected PKCS#12 export of a Developer ID Application certificate and private key, and its password. |
| `NOTARY_KEY_BASE64`, `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` | Base64-encoded App Store Connect API key file, key ID and issuer ID for [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). |
| `SPARKLE_PRIVATE_KEY` | Optional Ed25519 signing key for automatic updates. |

For automatic updates, run `"$(./script/prepare_sparkle.sh)/bin/generate_keys"` on a trusted Mac and follow [Sparkle’s signing instructions](https://sparkle-project.org/documentation/publishing/). Store the public key in the environment variable `SPARKLE_PUBLIC_KEY`. Back up the private key securely. Subsequent releases must keep the same signing identity and provide a signed [update feed](https://github.com/declanhuggins/keira/releases/latest/download/appcast.xml).

## Prepare a draft

1. Check the intended commit on `main` against both [required checks](../.github/workflows/check.yml). Verify `KEIRA_RENDERER=mit ./script/check.sh --full` on a physical Apple silicon Mac. Hosted virtual machines may lack Metal features needed for [renderer tests](SCENE_RENDERER_COMPONENT.md).
2. Start **Prepare signed Mac release** from `main`. Enter an unused, increasing version such as `1.2.3`, without a leading `v`. The workflow rejects existing releases and drafts with the same version. Build numbers are 10000 × major + 100 × minor + patch + 1, up to version 999.99.99.
3. Select **Create a GitHub draft** to retain the artifacts. Leave it unchecked to test signing and notarization without creating a release. Select **Include Sparkle** if the app should support automatic updates.
4. Review the Actions summary for the commit and Apple submission ID. The signing job checks the stapled app with Gatekeeper, verifies the archives and checks that `main` still points at the tested revision before creating a draft.

## Review the files

For version `1.2.3` the release tag is `v1.2.3` and the following files are attached.

- `Keira-1.2.3-macOS-arm64.zip` contains the signed app, Swift scene renderer and screen saver. The signed app includes the separately notarized Lock Screen provider. Verify both stapled tickets and test the first wallpaper selection in System Settings. Release builds omit the companion listener and pairing UI.
- `Keira-1.2.3-source.tar.gz` contains the corresponding [source](../script/source_archive.py) and both [MIT notices](../LICENSING.md).
- `appcast.xml` is present only when Sparkle is enabled.
- `SHA256SUMS` covers the archives and any update feed. Verify the downloaded files with `shasum -a 256 -c SHA256SUMS`.

Check the draft’s target commit and version against the signed app and its source. Keep Workshop content, shared assets, credentials and private captures out of the archives.

## Test the build

- Install from the ZIP on a clean Mac with Gatekeeper enabled. Check the oldest supported macOS version and the current version. Verify the bundle identifier, version and bundled notices.
- Exercise the Library, Discover, inspector and compact browser at minimum and full window widths. Check keyboard navigation, VoiceOver, focus rings, Reduce Motion and both appearances.
- Apply a wallpaper, pause and resume from the menu bar, and check that display assignments survive a relaunch. Verify that a Release build omits pairing even for a profile that had it enabled.
- For Sparkle builds, upgrade a previous version from a staging feed. Verify desktop state, unsaved editor prompts, rollback and rejection of a modified archive. Confirm that the existing wallpaper provider remains intact.

## Publish

Describe user-visible changes, migration steps and known compatibility gaps above the [generated notes](../.github/release.yml). Retain the installation instructions and the single hidden `keira-macos-signed-notarized` marker used to identify verified downloads.

After publication, check the [Mac download](https://keiraengine.com/download/), release notes and optional update feed. Compare the downloaded ZIP with `SHA256SUMS`. Keep published archives and matching sources available. Ship fixes under a new version.

## Test a clean installation

On a disposable Apple silicon Mac running macOS 26 or later, extract the signed ZIP and run the following from the repository root. Use a build without Sparkle. Replace the app path and version with the values for the build under test.

```sh
python3 script/Tests/smoke_mac_install.py /path/to/Keira.app 1.0.0 --disposable-mac
```

The test checks Gatekeeper and the bundle metadata, installs Keira in Applications, launches it and opens a sample wallpaper through Finder’s document handler. It checks the imported copy after removing the sample archive. It leaves the app and imported wallpaper on the test Mac.
