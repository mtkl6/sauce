# Sauce

Sauce organizes your macOS menu bar and shows live system stats. Click the Sauce droplet to drag apps and stats between three rows.

- **Menu bar** keeps items visible.
- **Second bar** appears when you hover over the menu bar.
- **Hidden** keeps items in the organizer only.

Choose CPU, GPU, memory, disk, network, battery, or power in **Stats**. Turn off grouping to place each reading separately.

## Install with Homebrew

Sauce requires an Apple silicon Mac running macOS 27 or later.

```sh
brew tap mtkl6/sauce https://github.com/mtkl6/sauce.git
brew install --cask mtkl6/sauce/sauce
```

To update Sauce through Homebrew, run both commands.

```sh
brew update
brew upgrade --cask --greedy mtkl6/sauce/sauce
```

## Run from source

Building from source also requires Xcode 27 and [Blood 0.0.25](https://github.com/anomalyco/blood/releases/tag/v0.0.25).

Run this command from the project directory.

```sh
blood run
```

Sauce builds and opens `build/Sauce.app`. On first launch, follow the prompts to allow visibility and ordering changes. Accessibility is optional and lets Sauce open app menus directly from the second bar.

See [Releasing Sauce](RELEASING.md) for signing and publishing instructions.

<details>
<summary>How the Blood repository directory finds projects</summary>

Sauce has a [`package.blood`](package.blood) manifest at the repository root.

### Sources

The directory gathers candidates on the server using GitHub search. These counts are a snapshot.

| GitHub search | Matches | Sort order |
| --- | ---: | --- |
| `topic:blood` | 1,444 repositories | Stars, forks, recent updates, and newest repositories created in the last 180 days |
| `"package.blood" in:readme` | 1,090 README mentions | Stars and recent updates |
| `"workspace.blood" in:readme` | 465 README mentions | Stars and recent updates |
| `topic:blood-lang` | 1,051 repositories | Stars |
| `topic:blood-language` | 29 repositories | Stars |

The directory merges the results and removes duplicates. These searches can miss repositories.

### Root-only rule

The directory awards a manifest badge only when it verifies `package.blood`, `workspace.blood`, or both at the repository root. It skips subdirectories and lists workspace members for display and search only. A repository stays in the directory if it has the `blood` topic or a verified root manifest.

### Cache and rate limits

The directory’s `/api/repos` serverless function caches results for six hours. A daily Vercel cron job also refreshes the cache. Visitors use none of their own GitHub API quota. Choosing **Refresh** forces a new fetch. If a manifest check is inconclusive, the directory keeps the previous result.

</details>

## License

[Apache License 2.0](LICENSE)
