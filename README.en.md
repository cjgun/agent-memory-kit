# agent-memory-kit

[Русский](README.md) · [![tests](https://github.com/cjgun/agent-memory-kit/actions/workflows/tests.yml/badge.svg)](https://github.com/cjgun/agent-memory-kit/actions/workflows/tests.yml)

A long-term memory framework for Claude Code with notes, consistency checks,
search without a model, the `guard-bash` safeguard, and a git copy. For people
who work with Claude Code every day on long-running projects. Runs on Linux
under the MIT license.

Requirements: Linux, Python 3.9+ (CI: 3.10 and 3.12), git, `rsync`. For Claude Code versions, see [compatibility](docs/compatibility.md).

- [Quick start](#quick-start)
- [How memory is organized](#how-memory-is-organized)
- [Commands](#commands)
- [The guard-bash safeguard](#the-guard-bash-safeguard)
- [What the kit does not do](#what-the-kit-does-not-do)
- [Documentation](#documentation)
- [License](#license)

## Quick start

Use an existing Claude Code project directory.

```bash
git clone https://github.com/cjgun/agent-memory-kit
cd agent-memory-kit
./install.sh --project /path/to/project
cd /path/to/project
```

**Without `--project`, the memory is installed for your home directory as if it were a project: every Claude Code session without its own directory shares one memory. Always pass `--project` for a project directory.**

If `~/.local/bin` is missing from `PATH`, the installer warns you. Add the directory
to `~/.bashrc` and apply the setting in your current shell.

```bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
export PATH="$HOME/.local/bin:$PATH"
```

See the [installation guide](docs/install.md) for installer flags, installed
files, and timer setup.

Add a note to the template's `example` area (index `area-example.md`). `--title`
sets the index title, `--desc` sets the search description, and `--hook` tells the
agent when to open the note. `--verified today` records today's verification date.

```bash
memory-new site-copy-before-edit --desc "Site edits: back up first, edit the source" --type feedback --area example --title "Site edits: backup before editing" --hook "open before any site edit" --verified today <<'TXT'
**Fact:** the site source lives in the working repository.
**Why:** an edit made to the server copy is lost on the next deploy.
**How to apply:** before editing, take a backup with the date in its name.
TXT
```

Find the note with `memory-find deploy` and check the structure with `memory-lint`.
The commands print their messages in Russian; the templates are in Russian too.

```text
$ memory-new site-copy-before-edit ...
memory-new: site-copy-before-edit.md, строка в area-example.md
замечаний нет

$ memory-find deploy
site-copy-before-edit.md [1] - Site edits: back up first, edit the source
    10: **Why:** an edit made to the server copy is lost on the next deploy.

$ memory-lint
MEMORY.md: 3.6 КБ, 37 строк, открытое 1 строк; заметок 4 (устарело 0, архив 0)
замечаний нет
```

The number in brackets is the match score. Matching lines follow the description.

## How memory is organized

```text
~/.claude/projects/<slug>/memory/   # or the directory set by autoMemoryDirectory
  MEMORY.md                        # rules and pointers to areas and open tasks
  area-<topic>.md                   # area index, one line per note
  open-<topic>.md                   # open tasks for the area, one line per task
  <note>.md                        # front matter, fact, reasoning, and application
  _aliases.json                    # search synonyms and abbreviations
```

1. **`MEMORY.md`** loads into context at the start of the session. Keep rules,
   restrictions, and pointers here. By default, `memory-lint` checks the limits
   of 15 KB and 150 lines.
2. **The area index** shows which notes cover a topic and when to read them.
   Open the index when you start work in that area. Open `open-<topic>.md` to
   pick up unfinished work.
3. **A note** records one fact or decision. Its front matter contains `name`,
   `description`, and `type`. `verified` records the date of the last check.
   With no `status` field, the note is current. `stale` marks outdated information
   and `archive` marks history.

The commands use `MEM_DIR` or the current project's settings to find memory.
In git, memory belongs to the repository root. `memory-lint --compat` shows
how the directory was chosen.
[Compatibility and memory directory selection](docs/compatibility.md)

Skills in `~/.claude/skills` describe workflows. `skills-rotate --apply` moves
unused skills to `~/.claude/skills-off` so their descriptions stop using context.
The list of skills you can restore is in `skills-off/INDEX.md`.

## Commands

| Command | What it does | Example |
|---|---|---|
| `memory-new` | Creates a note from stdin, adds an index entry, and calls `memory-lint`. | `memory-new site-copy-before-edit ...` (full command above) |
| `memory-find` | Searches names, descriptions, and bodies without a model. Handles word forms and synonyms, and shows matching lines and open tasks. | `memory-find копия`, `memory-find --selftest` |
| `memory-lint` | Checks sizes, indexes, links, duplicates, and settings. Exit code 1 means there are issues. `--pairs` shows similar notes. `--compat` shows the Claude Code version, how the memory directory was chosen, and compatibility issues. | `memory-lint`, `memory-lint --pairs`, `memory-lint --compat` |
| `memory-stale` | Shows verification dates for an area and its subindexes. Skips archived notes. With no area, checks all indexes and `[[...]]` links. | `memory-stale example`, `memory-stale` |
| `memory-sync` | Collects memory from registered projects, skills, commands, hooks, and hook settings in git. Checks files for signs of secrets. | `memory-sync --no-push` |
| `rules-check` | Checks that work is saved before manual `/compact`. Checks file text, Bash commands, and final answers against `rules-check.json`. | `rules-check --check-config`, `rules-check --unsaved session.jsonl` |
| `skills-rotate` | Lists skills unused for 14 days. `--apply` removes them from the session list. A Skill invocation, a user typing `/name`, or a read of the skill file counts as use. | `skills-rotate --apply`, `skills-rotate --back example-skill` |
| `guard-bash` (hook) | Checks Bash commands before execution. Reads rules from `guard-rules.json` alongside `guard-bash.py`. | Rule against forced pushes to `main` |
| `memory-find-hook` | Suggests relevant notes on the first message of the session. | `echo '{"prompt":"почему падает бэкап","session_id":"t"}' \| memory-find-hook --test` |
| `install.sh` | Installs commands, memory templates, instructions, hook files, and hook registration. | `./install.sh --project /path/to/project --dry-run` |

`precompact-hint.sh` adds instructions to the summary about what to keep during compaction.
[Hook registration](docs/install.md#файлы-и-настройки)

By default, `memory-sync` builds the copy in `~/agent-brain`. It only commits
and scans paths managed by the kit. It sends copies to configured destinations
with a normal push without `--force`. `--no-push` keeps the commit local. On
error, the command returns 1 and logs to `~/.cache/agent-memory-kit/memory-sync.log`.
[Restore from a copy](docs/restore.md)

## The guard-bash safeguard

`guard-bash` blocks common dangerous Bash commands using rules in
`guard-rules.json`. The kit includes rules for recursive deletion of the
root directory, home directories, and several system directories, and for
forced pushes to `main` and `master`. Rules for writes to a production
database and file deletion on a production server over ssh use the example hosts `prod-db.example` and
`prod-app.example`. Replace these with your own hosts.

After the owner approves a specific action, add
`# owner-ok: <what was approved>` to the command. By default, the hook honors
and logs that comment. Set `"allow_owner_ok": false` to disable these comments.
The safeguard checks command text. OS permissions provide process isolation.
[Security boundaries](SECURITY.md)

## What the kit does not do

- It never calls a model or uses tokens. Python and Bash scripts run the search
  and checks.
- It does not send notes to the cloud on its own. Git copies go only to the
  destinations you configure. Data in Anthropic's cloud or another provider's
  cloud is outside the kit's scope.
- It is not designed to store secrets. Put paths to their sources in notes. The copy
  filter checks for signs of secrets, and git history needs separate cleanup.
- It does not replace system and project backups. `memory-sync` collects memory
  files and kit configuration. By default, the copy includes only the `hooks`
  section of settings and preserves skill symlinks. `SYNC_FULL_SETTINGS=1` and
  `SYNC_COPY_LINKS=1` change that behavior.
- Installation and copy creation require git. The working project itself can
  be a plain directory without a repository.

## Documentation

- [Installation and hook registration](docs/install.md) (in Russian)
- [Restore from a copy](docs/restore.md) (in Russian)
- [Claude Code compatibility](docs/compatibility.md) (in Russian)
- [Rules and working routine](docs/rules.md) (in Russian)
- [Upgrade from the first version](docs/upgrade.md) (in Russian)
- [Contributing](CONTRIBUTING.md)
- [Security](SECURITY.md)
- [Changelog](CHANGELOG.md)

CI runs tests on pushes to `main` and pull requests, on Ubuntu 22.04 and 24.04.

## License

MIT. See [LICENSE](LICENSE).
