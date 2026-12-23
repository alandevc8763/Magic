#!/usr/bin/env python3
"""Creates the repository "aurora", a made-up weather app, for the UI test and the pictures of the README.

Usage: scripts/demo-repo.py <directory>
The directory gets "aurora", its remotes "remote.git" and "backup.git", "library.git", which can be added as a submodule,
and the small repositories "harbor" (two commits ahead), "lantern" (three behind, one change) and "compass".
"""
import pathlib
import subprocess
import sys
import time

root = pathlib.Path(sys.argv[1]).resolve()
work = root / "aurora"
FEATURES = ["Forecast for a week", "Rain radar", "Works offline"]
readme = ["# Aurora", "", "A tiny weather app.", "", "## Features", ""] + [f"- {f}" for f in FEATURES] + ["", "## Places", ""]
readme += [f"- Place {n}" for n in range(1, 121)] + ["", "## Build", "", "Run make.", ""]


def git(*arguments, cwd=work, **options):
    subprocess.run(["git", *arguments], cwd=cwd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **options)


stream = []
marks = {}
count = 0
now = int(time.time())


def commit(branch, author, subject, files, start=None, merge=None):
    global count
    count += 1
    stamp = f"{author} <{author.lower()}@example.com> {now - (120 - count) * 19000} +0000"
    stream.extend([f"commit refs/heads/{branch}", f"mark :{count}", f"author {stamp}", f"committer {stamp}",
                   f"data {len(subject.encode())}", subject])
    if start:
        stream.append(f"from :{marks[start]}")
    if merge:
        stream.append(f"merge :{marks[merge]}")
    for path, text in files.items():
        stream.extend([f"M 100644 inline {path}", f"data {len(text.encode())}", text])
    marks[branch] = count


def tag(name):
    stream.extend([f"reset refs/tags/{name}", f"from :{marks['main']}", ""])


def text(*lines):
    return "\n".join(lines) + "\n"


assets = {f"assets/icons/weather-{n:03}.svg": text(f"<svg id='{n}'/>") for n in range(1, 251)}
commit("main", "Mei", "Start the project", {"README.md": "\n".join(readme), "src/main.swift": text("start()"), **assets})
people = ["Mei", "Noah", "Lina"]
for n in range(1, 81):
    readme[11 + n] = f"- Place {n}, with radar"
    commit("main", people[n % 3], f"{'Fix the name of' if n % 9 == 0 else 'Add radar to'} place {n}", {"README.md": "\n".join(readme)})
tag("v0.1")
commit("feature/radar", "Lina", "Draw the rain radar", {"src/radar.swift": text("draw()")}, start="main")
commit("feature/radar", "Lina", "Animate the radar", {"src/radar.swift": text("draw()", "animate()")})
commit("main", "Noah", "Cache the last forecast", {"src/cache.swift": text("let cache = Cache()")})
commit("fix/timezone", "Mei", "Fix the time zone of a place", {"src/forecast.swift": text("let zone = place.timeZone")}, start="main")
commit("main", "Lina", "Add a dark theme", {"src/theme.swift": text("enum Theme { case dark }")})
commit("main", "Noah", "Merge branch 'feature/radar'", {"src/radar.swift": text("draw()", "animate()")}, merge="feature/radar")
commit("main", "Noah", "Tidy up the layout", {"src/main.swift": text("layout()", "start()")})
commit("main", "Noah", "Merge branch 'fix/timezone'", {"src/forecast.swift": text("let zone = place.timeZone")}, merge="fix/timezone")
tag("v0.2")
commit("feature/widgets", "Mei", "Add a small widget", {"src/widget.swift": text("show(widget)")}, start="main")
commit("feature/widgets", "Mei", "Refresh the widget every hour", {"src/widget.swift": text("show(widget)", "refresh(every: .hour)")})
commit("main", "Lina", "Speed up the first start", {"src/cache.swift": text("let cache = Cache()", "cache.preload()")})
commit("main", "Mei", "Merge branch 'feature/widgets'", {"src/widget.swift": text("show(widget)", "refresh(every: .hour)")}, merge="feature/widgets")
commit("main", "Noah", "Round the wind speed", {"src/forecast.swift": text("let zone = place.timeZone", "let wind = speed.rounded()")})

work.mkdir(parents=True)
git("init", "-b", "main")
git("fast-import", "--quiet", input="\n".join(stream).encode() + b"\n")
git("reset", "--hard")
git("config", "user.name", "Mei")
git("config", "user.email", "mei@example.com")
git("init", "--bare", "-b", "main", str(root / "remote.git"))
git("remote", "add", "origin", str(root / "remote.git"))
git("push", "-u", "origin", "main", "feature/widgets")
git("init", "--bare", "-b", "main", str(root / "backup.git"))
git("remote", "add", "backup", str(root / "backup.git"))
git("init", "--bare", "-b", "main", str(root / "library.git"))
git("push", str(root / "library.git"), "v0.1:refs/heads/main")

# Two separate hunks which are not staged, and a staged file.
readme[2] = "A tiny weather app for your Mac."
readme[-2] = "Run make, then open the app."
(work / "README.md").write_text("\n".join(readme))
(work / "src/theme.swift").write_text(text("enum Theme { case light, dark }"))
git("add", "src/theme.swift")


def small(name, branch, ahead=0, behind=0, change=False):
    path = root / name
    path.mkdir()
    git("init", "-b", branch, cwd=path)
    git("config", "user.name", "Mei", cwd=path)
    git("config", "user.email", "mei@example.com", cwd=path)
    for number in range(4 + ahead):
        (path / "notes.txt").write_text(f"{number}\n")
        git("add", ".", cwd=path)
        git("commit", "-m", f"Note {number}", cwd=path)
        if number == 3:
            git("clone", "--bare", ".", str(root / f"{name}.git"), cwd=path)
            git("remote", "add", "origin", str(root / f"{name}.git"), cwd=path)
            git("fetch", "origin", cwd=path)
            git("branch", "--set-upstream-to", f"origin/{branch}", cwd=path)
    if behind:
        git("reset", "--hard", f"HEAD~{behind}", cwd=path)
    if change:
        (path / "draft.txt").write_text("draft\n")


small("harbor", "main", ahead=2)
small("lantern", "develop", behind=3, change=True)
small("compass", "feature/offline-maps-with-contour-lines-and-shading")
