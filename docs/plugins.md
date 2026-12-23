# Plugins

A plugin is a folder in `~/Library/Application Support/Magic/Plugins/` with a `plugin.json` and an executable. Create a template in **Settings > Plugins**, and enable it there.

```json
{
  "name": "Commits by Author",
  "description": "Counts the commits of each author.",
  "context": "repository",
  "executable": "run.sh",
  "confirm": false
}
```

| Key | Meaning |
| --- | --- |
| `name`, `description` | What Magic shows |
| `context` | Where it appears: `repository` in the toolbar, `commit` or `file` in the context menus |
| `executable` | The file to run, in the same folder |
| `confirm` | Whether Magic asks first |

The plugin runs in the root of the repository, with these environment variables:

| Variable | Value |
| --- | --- |
| `MAGIC_REPOSITORY` | Path of the repository |
| `MAGIC_BRANCH` | Current branch, empty if there is none |
| `MAGIC_COMMIT` | SHA of the selected commit |
| `MAGIC_FILES` | Selected files, one path per line |
| `MAGIC_PLUGIN` | Folder of the plugin |

Magic shows the output in a window. An exit code other than 0 is a failure.

A plugin runs with your permissions. Enable only those you trust.
