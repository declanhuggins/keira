# Security policy

Please keep suspected vulnerabilities out of public issues, pull requests and logs. This includes unexpected file or network access by a wallpaper, a Steam credential leak, pairing without consent or a problem verifying an update.

## Report privately

Use **Security → Report a vulnerability** on the [Keira security page](https://github.com/declanhuggins/keira/security) when private reporting is available. While the repository is private, contact the maintainer directly through the private channel used to invite you. If the reporting option is unavailable, arrange a private channel with [the maintainer](https://github.com/declanhuggins) before sending details.

Include the Keira version or commit, operating system, affected component, observed impact and minimal steps to reproduce. Prefer a synthetic example. Omit private files, credentials, pairing codes, personal paths and third-party assets. If a credential was disclosed, revoke it with its provider.

## Supported versions

During development we investigate reports against the current `main` branch. After launch, security updates will target the latest stable release. If you can still reproduce an older issue on a current build, include both versions.

Maintainers should acknowledge reports privately, agree on a disclosure plan with the reporter, and verify the fix before publishing an advisory and release notes. Ask before crediting a reporter by name.
