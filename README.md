<div align="center">
  <img src="Resources/AppIcon.svg" alt="" width="160">
  <h1>Magic</h1>
  <p><b>Git for your Mac. Native, fast, and all in one window.</b></p>
  <p>English · <a href="README_TW.md">繁體中文</a></p>
  <p>
    <img src="https://img.shields.io/badge/macOS-14%2B-black?style=flat-square" alt="macOS 14 or newer">
    <img src="https://img.shields.io/badge/Swift-5-orange?style=flat-square" alt="Swift 5">
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL_v3-blue?style=flat-square" alt="GPL v3"></a>
  </p>
</div>

<p align="center">
  <img src="docs/images/en/history.png" alt="The commit history in Magic" width="1000">
</p>

**Mac + Git = Magic.** See where your branches went, stage exactly the lines you mean, and commit, without a stack of dialogs. Magic runs the `git` you already have, so your configuration, hooks and credentials keep working.

## Features

- **All your projects**: Branch, changes and unpushed commits of each one in a list you can filter and pin
- **History at a glance**: A colored graph of every branch, with search by subject, author or SHA
- **Fast on big repositories**: The first commits show in about 0.1 s, even when 100,000 are loaded
- **Precise commits**: Stage a file, a hunk or a single line, right next to the commit message
- **File history and blame**: Follow a file across renames, and look behind any change
- **Interactive rebase**: Drag to reorder, squash, reword or drop commits
- **Everyday Git**: Branch, merge, cherry-pick, revert, reset, stash, ignore, manage remotes and tags, fetch, pull, and push to the remote and branch you choose
- **Undo**: Bring back discarded changes, and undo a commit, reset, merge, rebase, pull or deleted branch
- **Clear diffs**: Changed parts within a line, side by side, without white space, and pictures before and after
- **Submodules and worktrees**: Their state is in the sidebar, next to your branches
- **Your own tools**: Plugins put your scripts into the toolbar and the menus

## Install

Magic needs macOS 14 or newer and the Command Line Tools (`xcode-select --install`). It is built on your Mac, which takes about a minute.

```bash
curl -fsSL https://raw.githubusercontent.com/alandevc8763/Magic/main/install.sh | bash
```

Magic updates itself: it asks GitHub for a new version every few hours, downloads it in the background, and installs it when you click **Update** or quit. You can turn this off in **Settings > General**. To uninstall, move `Magic.app` to the Trash.

<details>
<summary><b>Options</b></summary>

```bash
curl -fsSL https://raw.githubusercontent.com/alandevc8763/Magic/main/install.sh | bash -s -- --lang zh-Hant
```

| Option | Meaning |
| --- | --- |
| `--lang en` | English, the default of a new installation |
| `--lang zh-Hant` | Traditional Chinese |
| `--lang system` | The language of macOS |
| `--prefix DIRECTORY` | Where to put the app. Default: `/Applications` |

You can change the language later in **Settings > General**.

</details>

## Using Magic

### Commit what you mean

<img src="docs/images/en/changes.png" alt="Staging a hunk" width="1000">

Click **Stage Hunk**, or select lines in the diff to stage only those. Edits you make elsewhere show up by themselves.

### Find out why a line is there

<img src="docs/images/en/blame.png" alt="Blame of a file" width="1000">

Press ⇧⌘O and type a part of a path. In blame, step back to the version before a change, as often as you need.

### Shortcuts

| Keys | Action |
| --- | --- |
| ⌘0 | Show all projects |
| ⌘1, ⌘2 | Changes, History |
| ⌘↩ | Commit |
| ⇧⌘F, ⇧⌘L, ⇧⌘P | Fetch, Pull, Push |
| ⌘. | Cancel a fetch, pull or push |
| ⌥⌘Z | Undo a discard, commit, reset, merge or rebase |
| ⇧⌘B | Create a branch |
| ⇧⌘O | Find a file |
| ⌃⌘T | Open the folder in your terminal. Choose the app in Settings > General |
| ⇧⌘N | Clone |
| ⌘R | Refresh |

## Keeping Up with the Remote

Magic fetches from the remotes of open repositories every 15 minutes, and tells you about new commits and branches at the top of the window. It never merges anything by itself. Remote branches which have been deleted on the server disappear from the sidebar, your local branches stay. Change the interval or turn it off in **Settings > General**.

A remote which wants a password, or a server SSH does not know yet, is asked about in a window. Magic itself saves no passwords: git keeps them in the macOS keychain unless you have configured it differently. If fetching in the background fails, a message at the top of the window says so. A server which stops answering is given up after about a minute.

## Safe by Default

- Magic asks before it discards changes, deletes a branch or a stash, or aborts a merge
- Before it discards, commits, resets, merges, rebases, pulls or deletes a branch, a tag or a stash, Magic saves the current state. **Undo** (⌥⌘Z) brings it back, and can be undone as well. Remotes are never changed by it
- The last 50 states are kept for 30 days inside the repository, under `refs/magic/undo`. So a discarded password is still in `.git`. **Clear List…** in the undo window forgets the states, and git deletes their contents when it next cleans up, usually after two weeks. `git log --all` shows the states in the list. A push of branches or tags does not include them, `git push --mirror` does
- Discarded untracked files go to the Trash as well. Those over 100 MB are only there
- A force push shows the commits it replaces, and is rejected if somebody has pushed others since
- Resetting a branch, and discarding files, hunks or lines, tell you what is lost before anything happens
- Plugins stay off until you enable them

## Plugins

A plugin is a script and a small description. **Settings > Plugins** creates one to start from, and [docs/plugins.md](docs/plugins.md) explains the format.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) has the structure of the project, and how to build and test it.

## License

[GPL-3.0](LICENSE)
