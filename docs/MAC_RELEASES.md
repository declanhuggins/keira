# Mac distribution

The [MIT source package](../LICENSING.md) includes the Swift renderer. Releases force `KEIRA_RENDERER=mit`. Confirm the [renderer acceptance checks](SCENE_RENDERER_COMPONENT.md) before publishing. Keep Workshop content, shared assets, credentials and private benchmark captures out of the release.

## What ships

- Tag `v0.1.0`, release title `Keira 0.1.0`, application `Keira.app`, display name Keira, bundle identifier `com.keiraengine.keira`.
- `Keira-0.1.0-macOS-arm64.zip` contains the signed and stapled Mac app with the renderer and public screen saver. The separate experimental macOS 26 wallpaper provider is a source-build option. It stays outside this archive and is never replaced by Sparkle.
- `Keira-0.1.0-source.tar.gz` is a deterministic native source archive, built by `script/source_archive.py` from a clean checkout. Verify both MIT notices before distributing.
- `SHA256SUMS` covers both archives. Leaving **Include Sparkle** off keeps the binary free of the updater and its additional third-party components. Selecting the option (`KEIRA_WITH_SPARKLE=1` locally) signs and includes `appcast.xml` and adds it to the checksums. Only that build uses the [public update feed](https://github.com/declanhuggins/keira/releases/latest/download/appcast.xml). A private draft cannot serve the public feed.

## One-time setup for the maintainer

1. Open the **distribution** environment on the GitHub repository. Limit deployment to the reviewed main branch. Keep the repository private until the redistribution review, public launch and signed-update exercise are complete. Use a separate staging feed to exercise updates while private.
2. Export a **Developer ID Application** certificate and its private key from Keychain Access in password-protected PKCS#12 format. Save its base64 contents in environment secret `DEVELOPER_ID_P12_BASE64` and its password in `DEVELOPER_ID_PASSWORD`. An Apple Development certificate cannot be used here.
3. Configure the [Apple notary service](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) using a team App Store Connect API key. Set `NOTARY_KEY_BASE64` to the base64-encoded p8, and `NOTARY_KEY_ID` and `NOTARY_ISSUER_ID` to its IDs. Use a separate key for this workflow. Never put these values in the project.
4. For optional updates, run `"$(./script/prepare_sparkle.sh)/bin/generate_keys"` once on a trusted Mac. Back up the private key securely. Set the environment variable in GitHub **Variables** named `SPARKLE_PUBLIC_KEY` to the public Ed25519 key. Use the [Sparkle signing instructions](https://sparkle-project.org/documentation/publishing/) to export the private key into environment secret `SPARKLE_PRIVATE_KEY`. Keep this signing identity stable across versions. The release workflow reads the key through standard input.
5. Confirm **Mac and companion checks** passes on the clean Apple silicon runner with the selected Xcode, then open **Prepare signed Mac release** on main. Supply only the numeric version. The workflow accepts stable versions through 999.99.99. Build numbers are 10000 × major + 100 × minor + patch + 1. Reusing a tag or going backward fails validation.

## Release review

The workflow runs the full suite, signs nested components, submits the ZIP, checks acceptance, staples the application, verifies Gatekeeper, regenerates the ZIP, optionally signs the feed and writes a draft against the exact commit. The first release may need hand-written notes. Check the tag target before publishing. The draft is a review boundary. Publishing and repository visibility are manual actions.

- [ ] Verify a fresh download on a clean Mac with Gatekeeper enabled and no development certificate. Check Finder name, version, signatures, bundled notices and source archive.
- [ ] Install a prior signed build, update from the staging feed, then verify desktop state, unsaved editor prompts, rollback behavior and rejection of an altered archive. Verify the existing provider is left alone.
- [ ] Review the draft and check the publicly hosted feed and versioned archive URLs once published. Keep full archives and matching sources available. Ship a higher-numbered fix if a release needs replacement.

Developer builds omit update checking unless `KEIRA_SPARKLE_PUBLIC_KEY` is explicitly set. Updater-enabled builds use Sparkle's standard update consent prompt and the Keira application menu. The app requests no new entitlements for these checks. Local development still uses `script/update_live.sh`.

