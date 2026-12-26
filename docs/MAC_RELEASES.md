# Mac distribution

The [MIT source package](../LICENSING.md) includes the Swift renderer. Releases force `KEIRA_RENDERER=mit`. Confirm the [renderer acceptance checks](SCENE_RENDERER_COMPONENT.md) before publishing. Keep Workshop content, shared assets, credentials and private benchmark captures out of the release.

## Mac release scope

Keira ships for Apple silicon Macs running macOS 26 or later. The iPhone and
iPad companion is in development for iOS 26 and iPadOS 26 or later. Keep its source
and tests in the repository. Release builds omit the pairing page in Settings, QR codes,
Bonjour advertisement and mobile listener. Mac Scene exports still work locally.

- [ ] Test with a clean account and a profile that previously enabled pairing. Confirm Settings has no **iPhone & iPad** page or search result and the app advertises no `_keira._tcp` service.
- [ ] Check the [companion page](https://keiraengine.com/companion/) and FAQ for accurate availability. Use the [capture plan](WEBSITE_SCENE_PREVIEWS.md) before replacing screenshots or recordings.

## Release files

Use `0.0.2` for the private rehearsal draft. Reserve `1.0.0` for the first public release. Run the workflow again on the reviewed commit with the official version before publishing. The version and build number are embedded in the signed app, so renaming rehearsal files cannot produce the official build.

The first public release uses these names.

- Tag `v1.0.0`, release title `Keira 1.0.0`, application `Keira.app`, display name Keira, bundle identifier `com.keiraengine.keira`.
- `Keira-1.0.0-macOS-arm64.zip` contains the signed and stapled Mac app with the renderer and public screen saver. The separate experimental macOS 26 wallpaper provider is a source-build option. It stays outside this archive and is never replaced by Sparkle.
- `Keira-1.0.0-source.tar.gz` is a deterministic native source archive, built by `script/source_archive.py` from a clean checkout. Verify both MIT notices before distributing.
- `SHA256SUMS` covers both archives. Leaving **Include Sparkle** off keeps the binary free of the updater and its additional third-party components. Selecting the option (`KEIRA_WITH_SPARKLE=1` locally) signs and includes `appcast.xml` and adds it to the checksums. Only that build uses the [public update feed](https://github.com/declanhuggins/keira/releases/latest/download/appcast.xml). A private draft cannot serve the public feed.

## One-time setup for the maintainer

1. Open the **distribution** environment on the GitHub repository. Limit deployment to the reviewed main branch. Keep the repository private until the redistribution review, public launch and signed-update exercise are complete. Use a separate staging feed to exercise updates while private.
2. Export a **Developer ID Application** certificate and its private key from Keychain Access in password-protected PKCS#12 format. Save its base64 contents in environment secret `DEVELOPER_ID_P12_BASE64` and its password in `DEVELOPER_ID_PASSWORD`. An Apple Development certificate cannot be used here.
3. Configure the [Apple notary service](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) using a team App Store Connect API key. Set `NOTARY_KEY_BASE64` to the base64-encoded p8, and `NOTARY_KEY_ID` and `NOTARY_ISSUER_ID` to its IDs. Use a separate key for this workflow. Never put these values in the project.
4. For optional updates, run `"$(./script/prepare_sparkle.sh)/bin/generate_keys"` once on a trusted Mac. Back up the private key securely. Set the environment variable in GitHub **Variables** named `SPARKLE_PUBLIC_KEY` to the public Ed25519 key. Use the [Sparkle signing instructions](https://sparkle-project.org/documentation/publishing/) to export the private key into environment secret `SPARKLE_PRIVATE_KEY`. Keep this signing identity stable across versions. The release workflow reads the key through standard input.
5. Confirm both jobs in [Checks](../.github/workflows/check.yml) pass. Run `KEIRA_RENDERER=mit ./script/codex_check.sh --full` at the same revision on a physical Apple silicon Mac. Hosted runners without a Metal device skip GPU playback and export. Some virtual GPUs advertise Metal but cannot render a reference mesh. Only the affected pixel checks can skip on those GitHub runners. Require the full renderer suite on a physical Mac before signing. Start [Prepare signed Mac release](../.github/workflows/release.yml) on the reviewed `main` commit. Supply the numeric version. Leave **Create a GitHub draft** unchecked for the first run. This sends the app to Apple for real notarization, verifies the extracted ZIP, records the submission ID in the Actions summary and discards the files without reserving a version. To retain a release, rerun on the same reviewed commit with **Create a GitHub draft** checked. This rebuilds and notarizes a fresh archive. Neither mode publishes. The workflow accepts stable versions through 999.99.99. Build numbers are 10000 × major + 100 × minor + patch + 1. Reusing a version, including an existing draft, fails validation. Once a stable release has shipped the Sparkle feed, each subsequent release must include it.

## Refresh the private 0.0.2 rehearsal

Use [Verify private Mac rehearsal](../.github/workflows/private-rehearsal.yml) only for the existing unpublished rehearsal while the repository is private and no `v0.0.2` tag exists. The manual workflow has read-only repository permissions. It cannot replace release assets, create a tag or publish. The regular distribution workflow still rejects reused versions.

1. Wait for all intended changes and the latest `main` checks. Save the draft metadata, download every existing asset and verify its GitHub digest and `SHA256SUMS`. Keep that backup until review is complete.
2. Select `build` on `main` and supply its full reviewed SHA. The macOS 26 job runs `swift test --filter NativeToolbarLayoutTests` before signing. The distribution job returns the signed, notarized and stapled ZIP, MIT sources and checksums in a private Actions artifact. A separate macOS 26 runner checks Gatekeeper, installs the app and imports a test wallpaper through Launch Services. Never run the installation test on a personal Mac.
3. Compare the sources with the reviewed checkout. Check both archives, signatures and ticket. Reconfirm the private draft, absence of a tag and unchanged `main`. Stage replacements on that draft under temporary names and download them again for byte comparison before switching names. Keep the old files recoverable. Set the draft target to the full SHA, refresh its notes and leave it unpublished.
4. Download all three final names and repeat the checks. Run `readback` with the same SHA and the verified ZIP’s SHA-256 to test that download on a fresh Mac. Remove superseded assets only after verification. Confirm exactly three assets, an unchanged `main`, no tag and a private draft. Record the tested hashes, workflow runs and any outstanding manual checks. This rehearsal has no Sparkle feed.

## Release review

GitHub runs the checks with read-only permissions. A separate job in the `distribution` environment signs the app and its nested components, submits the ZIP to Apple and staples the accepted ticket. It verifies the extracted final ZIP with codesign, stapler and Gatekeeper. If selected, Sparkle signs the feed before the source archive is added. The workflow checks the digests and verifies that `main` still points at the tested commit before creating a **draft**.

[Release categories](../.github/release.yml) group pull requests by label. Describe user-visible changes, migration steps and known compatibility gaps at the top of the draft. For the first release, include a short introduction and the supported Mac configuration. Keep the installation instructions and the single hidden `keira-macos-signed-notarized` line intact. The website uses it to identify publisher-reviewed releases. Only a maintainer publishes a release or makes the repository public.

- [ ] Compare the draft’s target commit with the reviewed revision. If a release draft predates a fix, use a new version unless refreshing the private rehearsal above. Editing the release notes does not replace the app or source archive.
- [ ] Verify a fresh download on a clean Mac with Gatekeeper enabled and no development certificate. Check Finder name, version, signatures, bundled notices and source archive.
- [ ] For updater builds, install a prior signed build, update from the staging feed, then verify desktop state, unsaved editor prompts, rollback behavior and rejection of an altered archive. Verify the existing provider is left alone.
- [ ] Review the draft and check the publicly hosted feed and versioned archive URLs once published. Keep full archives and matching sources available. Ship a higher-numbered fix if a release needs replacement.

### Mac interface checks

Check the release candidate on the oldest supported macOS version and on the current release. Use a test library and a separate test account. Follow Apple’s [macOS guidance](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos) and [menu bar conventions](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar).

- [ ] At minimum and full window sizes, check the sidebar, title, search, inspector and compact browser in light and dark appearances. Confirm that each toolbar action stays reachable when space is limited.
- [ ] At a window width of 794 pt, open search, focus the empty field, type “hope”, clear it and close search. Check Library, Favorites and Discover for an unexpected **»** overflow button or displaced actions. Verify the corrected app and the Discover recording separately.
- [ ] Inspect those same transitions frame by frame. The search capsule must keep its rounded left edge. The blue focus ring must follow the full curve whenever it is visible, including during opening and closing. Record the revision, measured width and frames for both the app and the Discover retake.
- [ ] Use only the keyboard to open Settings (⌘,), hide the sidebar (⌃⌘S), search (⌘F), open a result and return to the library. Check that editing a text field and navigating a sheet leave grid selection unchanged.
- [ ] Compare File, Edit, View and Wallpaper with no selection, one wallpaper, several wallpapers, Discover and the editor active. Verify that refresh and history operate on the current page. Cancel a new collection and confirm that nothing was saved.
- [ ] Compare the menu bar extra with Wallpaper during manual pause, an automatic pause, a temporary override and stopped playback. Check that a stopped wallpaper can be restarted.
- [ ] Cancel profile deletion, Workshop unsubscription and closing an unsaved draft. Verify that Escape preserves the original data and that Return never discards work.
- [ ] With VoiceOver, check selected thumbnails, named controls, notices and focus after dismissing sheets. With Reduce Motion enabled, verify grid scrolling and compact browser transitions.

## Website handoff

Maintain [keiraengine.com](https://keiraengine.com/) in the separate [keiraengine-com repository](https://github.com/declanhuggins/keiraengine-com). The [website Worker](https://github.com/declanhuggins/keiraengine-com/blob/main/worker/release.mjs) checks GitHub anonymously at runtime. Visitors use `/api/release` for availability and `/download/` for the Mac ZIP.

1. Before opening the repository, review the history, notices, bundled licenses and [media permissions](WEBSITE_SCENE_PREVIEWS.md). Check the issue chooser, branch and tag protections, distribution environment, [app links](IDENTITY.md), availability page and help redirects. Private repositories and drafts must leave the download pointing to the installation guide.
2. When the repository is public, enable private vulnerability reporting and test the [reporting path](../SECURITY.md) as a visitor. Verify the source link, issue forms and security policy.
3. After a stable release is published, the Worker checks its version, publisher marker, names, sizes and digests against `SHA256SUMS`. It checks the exact ZIP URL before redirecting and retains the last verified version and digest in a separate release cache. Preserve this record across website deployments. A release needs no website commit. The website’s `npm run release:sync` produces an optional local audit snapshot.
4. Verify the homepage, FAQ and guide show the same version. Download the ZIP through the site on a clean Mac, check its hash and follow the release notes link. If a published release needs a fix, ship a higher version.

Developer builds omit update checking unless `KEIRA_SPARKLE_PUBLIC_KEY` is explicitly set. Updater-enabled builds use Sparkle's standard update consent prompt and the Keira application menu. The app requests no new entitlements for these checks. Local development still uses `script/update_live.sh`.

