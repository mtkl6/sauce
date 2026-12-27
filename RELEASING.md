# Releasing Sauce

The [release workflow](.github/workflows/release.yml) runs when you publish a stable GitHub release. Pushes, pull requests, drafts and prereleases do not run it. Use a public repository so Sparkle and Homebrew can download the assets without authentication. The workflow needs to attach files after publication and write `Casks/sauce.rb` on the default branch. Check the repository’s release immutability and branch rules before publishing.

## Set up signing once

1. Download [Sparkle 2.11.1](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.1) and extract it. Run `bin/generate_keys --account sauce` on your Mac. Save the public key as the GitHub Actions repository variable `SPARKLE_PUBLIC_KEY`.
2. Run `bin/generate_keys --account sauce -x /path/to/private-key` with a private destination outside the checkout. Use `gh secret set SPARKLE_PRIVATE_KEY < /path/to/private-key` in the repository. Keep a secure backup. Future updates must use the same signing key. Never commit the private key.
3. For public distribution, set the Actions variables `DEVELOPER_ID` to the full Developer ID Application certificate name and `APPLE_TEAM_ID` to your team ID. Add the secrets `DEVELOPER_ID_P12` for the base64-encoded signing identity, `DEVELOPER_ID_PASSWORD` for the export password, `APPLE_ID` for the account email and `APPLE_APP_PASSWORD` for an app-specific password. With no `DEVELOPER_ID`, the workflow uses an ad hoc signature and skips notarization. Gatekeeper can block those downloads.

## Publish and install

Publish a release with a higher three-part version, such as `v0.2.0`. The workflow builds for Apple silicon, runs the Blood and native layout tests, then uploads a ZIP, SHA-256 checksum, signed appcast and Homebrew cask. The minimum system is macOS 27. The latest stable release also updates the cask on the default branch. A repository with immutable published releases needs a draft-based publishing workflow before enabling immutability.

Use the actual GitHub owner and repository in these commands.

```sh
brew tap OWNER/sauce https://github.com/OWNER/REPOSITORY.git
brew install --cask OWNER/sauce/sauce
```

Right-click the Sauce droplet and choose **Check for Updates** to use Sparkle. Release builds check on demand. A local `blood run` build has no release feed. To upgrade via Homebrew, use `brew update` followed by `brew upgrade --cask --greedy OWNER/sauce/sauce`.

See the [Sparkle signing guide](https://sparkle-project.org/documentation/) and [Apple’s notarization instructions](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).
