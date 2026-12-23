# Contributing

You need macOS 14 or newer and the Command Line Tools. Xcode is not required.

```bash
make          # build/Magic.app
make test     # Tests of the core, and whether every text is translated
make uitest   # Operates the real app in both languages, on a made-up repository
```

## Structure

```text
Sources/
  GitCore/        Runs git, parses its output, lays out the graph. No UI
  Magic/          The app
    App/          Entry point, windows and menus
    Repository/   Main window and sidebar. RepoStore is the state of one window
    History/      Commit graph and details
    Changes/      Staging, diff and commit
    Files/        File history, blame and file search
    Rebase/       Interactive rebase
    Topology/     Submodules and worktrees
    Plugins/      Loading and running plugins
    Settings/     Preferences and language
    Shared/       Helpers
Resources/        Info.plist, icon and the texts of each language
Tests/            CoreTests for GitCore, UITest for the app
scripts/          Build, tests and the made-up repository
docs/             Plugin format and pictures
```

## Rules

- git never runs on the main thread. Everything that changes a repository goes through `RepoStore.perform`
- Refreshes are merged, so git processes cannot pile up
- A row of the graph is final once it is shown. Do not sort or rebuild the graph
- Ask before anything that loses data

## Texts

English is the key. SwiftUI looks up the literals of its own views; wrap every other text in `L("…")`. Add the translation to `Resources/zh-Hant.lproj/Localizable.strings`. `make strings` reports what is missing or unused.

Keep `README.md` and `README_TW.md` in step. `scripts/uitest.sh en <directory>` takes the pictures.

## Icon

Edit `Resources/AppIcon.svg`, then run `scripts/make-icon.sh`.
