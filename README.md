# Havebee

<img src="Resources/AppIcon.png" width="96" alt="Havebee honeycomb icon">

**Your projects. Your agents. One hive.**

A native macOS workspace for AI coding agents. Keep projects, Git worktrees and
conversations together, with a real terminal for Claude Code, Codex, Gemini, Grok
or your shell.

Free and open source under [GPL-3.0-only](LICENSE). Created and maintained by
Luciano Sánchez. Contributions are welcome; the maintainer reviews changes and
publishes the official versions.

[Guía completa en español](docs/README.es.md) · [Contributing](CONTRIBUTING.md) ·
[Governance](GOVERNANCE.md) · [Security](SECURITY.md)

Canonical repository: [github.com/Lucsnchz/havebee](https://github.com/Lucsnchz/havebee).

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/images/home-en-light.png">
  <img src="docs/images/home-en.png" alt="Home: one session needs permission, three are waiting for you and two are working">
</picture>

## What it does

- **Projects → branches → sessions.** Work on several branches at once without
  mixing their terminals, commands or conversations.
- **Keep the conversation.** Claude and Codex can hand a conversation to each
  other, with a shared history and recovery of interrupted sessions and drafts.
- **See what needs you.** Session status, notifications, usage indicators and
  keyboard navigation help you find agents waiting for input.
- **Prepare Laravel worktrees.** Copy local environment files, install Composer
  and frontend dependencies, build assets and configure a separate Herd site.
  Review the setup before running it; database migrations are not automatic.
- **Handle Git in context.** See existing branches, create worktrees, review
  diffs and open pull requests or merge requests on the repository's host.
- **Remove worktrees deliberately.** Review uncommitted changes and unmerged
  commits, and choose separately whether to remove the local branch.
- **Use your existing tools.** Project commands and MCP configuration stay tied
  to the worktree. AI CLIs are installed separately and use your own accounts.

Two agents side by side, and a session next to its changes:

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/images/side-by-side-en-light.png">
  <img src="docs/images/side-by-side-en.png" alt="Claude Code and Codex working side by side in the same project">
</picture>

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/images/session-en-light.png">
  <img src="docs/images/session-en.png" alt="A Claude Code session next to the changed files of its branch">
</picture>

The app speaks English and Spanish: it follows your Mac's language, or the one
you choose in Settings → General. What it writes to your agents goes in that
language too, and what is yours (names, prompts, answers) is never translated.
The detailed user guide is in Spanish for now.

The application is early-stage software. Provider subscriptions and API charges
are separate from this free application.

## Privacy

Your projects, conversations and settings stay on your Mac. Each agent talks to
its own provider, as it does in any terminal. On its own, Havebee only contacts
havebee.com:

- **Update checks**, once a day.
- **An anonymous usage ping**, once a day, to know how many people use the app.
  It sends a random number created on your Mac, the Havebee version, the macOS
  version and whether the Mac is Apple Silicon or Intel. Havebee tells you
  before the first one. Turn it off there or in Settings → Privacy, which also
  deletes the number.

The server sees the request's IP address, like any website, and deletes that log
after 14 days; usage statistics never include it. The code is in
[`UsagePing.swift`](Sources/HiveCore/Logic/UsagePing.swift) (what is sent) and
[`UsageStats.swift`](Sources/HiveKit/Services/UsageStats.swift) (when).

## Build and run

Requirements:

- macOS 14 or later to run the app.
- Xcode with **Swift 6.2 or later** to build the pinned dependencies. The macOS
  version needed to run Xcode may be newer than the app's minimum version.
- Git. Install and authenticate any AI CLI you want to use separately.
- For Laravel setup: PHP, Composer and the project's frontend package manager;
  Laravel Herd is optional.

Clone the repository and build the app:

```bash
git clone https://github.com/Lucsnchz/havebee.git
cd havebee
scripts/build-app.sh
open build/Havebee.app
```

The app installs as **Havebee.app**. Its bundle identifier
(`com.lucianosanchez.hive`) and local data folder (`~/Library/Application Support/Hive`)
keep the original **Hive** name, so settings, sessions and history carry over
from older builds without migration.

To install the build, quit the running app first:

```bash
scripts/build-app.sh --install
```

This produces a locally signed development build, not an Apple-notarized
download. Official releases are built with `scripts/release.sh` (universal,
Developer ID signed and notarized) and update themselves through Sparkle; see
[Publicar una versión](docs/README.es.md#publicar-una-versión). The build script includes the project and third-party license notices
inside the app bundle. Build with the checked-in `Package.resolved`.

## Development

```bash
scripts/test.sh                         # complete test suite
scripts/test.sh HiveCoreTests           # core tests only
scripts/test.sh --snapshots /tmp/hive-ui # tests and rendered UI snapshots
scripts/textos.sh --check               # every text has its translation
scripts/imagenes.sh /tmp/havebee-images # the images above, with made-up projects
```

The tests use temporary projects and fake agent processes. UI tests need macOS
and a graphical login session. The [GitHub Actions workflow](.github/workflows/ci.yml)
runs the tests and builds the app on a hosted macOS runner.

To keep development app data separate from your normal workspace:

```bash
HIVE_HOME="$(mktemp -d)" swift run Hive
```

`HIVE_HOME` isolates this app's state and history; it does not isolate agent
accounts or their own configuration. Use disposable projects when testing
worktree setup, MCP edits or commands that modify files.

The package has three modules:

| Module | Responsibility |
| --- | --- |
| `HiveCore` | Models, Git, history, agent events and worktree preparation |
| `HiveKit` | SwiftUI/AppKit interface, terminal and application coordination |
| `hive-host` | The guardian: owns the terminals that keep running without Havebee (optional, off by default) |
| `havebee-menu` | The menu bar icon shown while something runs without Havebee |
| `Hive` | Application entry point |

Dependencies flow from `Hive` to `HiveKit` to `HiveCore`. See the
[Spanish architecture guide](docs/README.es.md#arquitectura) for details.

## Contribute

Start with an issue for substantial changes. Fork the repository, create a
branch and submit a pull request with the problem, solution and validation.
Read [CONTRIBUTING.md](CONTRIBUTING.md) for the Developer Certificate of Origin
and contribution requirements. See [GOVERNANCE.md](GOVERNANCE.md) for who decides
what is merged and released.

Do not put credentials, private conversations or customer data into issues,
pull requests, logs or screenshots. Report vulnerabilities using
[SECURITY.md](SECURITY.md).

## License and attribution

Copyright © 2026 Luciano Sánchez and contributors.

Original project code and documentation are licensed under the GNU General
Public License, **version 3 only** (`GPL-3.0-only`). You may use, modify and
redistribute the software, including commercially, under that license. It comes
without warranty; see [LICENSE](LICENSE) for the complete terms.

Third-party components retain their own licenses, listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [LICENSES](LICENSES).
The source license does not grant trademark rights; see
[TRADEMARKS.md](TRADEMARKS.md). This is an independent project, not an official
product of Anthropic, OpenAI, Google, xAI or Laravel.
