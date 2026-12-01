# agent-memory-kit

[Русский](README.md) · [![tests](https://github.com/cjgun/agent-memory-kit/actions/workflows/tests.yml/badge.svg)](https://github.com/cjgun/agent-memory-kit/actions/workflows/tests.yml)

A scaffold for long-term memory in Claude Code: a note structure, order checks, search
without a model, a safety catch for dangerous commands, and a git backup of all of it.

Claude Code loads `MEMORY.md` from the project memory directory into every session.
That stops being enough once there are hundreds of notes: the file grows and gets truncated,
notes duplicate and contradict each other, the agent forgets where things are. This kit
grew out of one agent's daily work on live infrastructure (servers, network, websites)
and keeps 400+ notes in order.

Language note: the commands print their messages in Russian, and so do the templates and
code comments. The search handles both Russian and English word endings.

## How the memory is laid out

```
~/.claude/projects/<project>/memory/       # or the directory from autoMemoryDirectory
  MEMORY.md            rules (always in context) + one line per area + one line per open list
  area-<topic>.md      area index: one line per note, opened before working in the topic
  open-<topic>.md      started and unfinished work in the area, one line per task
  <note>.md            one fact or decision: header (name, description, type), fact, why, how to apply
  _aliases.json        search synonyms (Latin/Cyrillic, abbreviations)
```

Three layers:
1. **MEMORY.md** - what the agent must always remember: working rules and prohibitions. Up to 15 KB.
2. **Area indexes** - the table of contents. The agent opens a topic index when it enters the topic,
   instead of holding everything at once.
3. **Notes** - facts. A note has `verified: YYYY-MM-DD` (when the fact was checked with a command) and
   `status`: no field - in force, `stale` - outdated, `archive` - history.

Skills (`~/.claude/skills`) describe how to work, not what happened; the ones not needed for a long
time move to `~/.claude/skills-off` and stop spending context.

## Commands

| Command | What it does |
|---|---|
| `memory-lint` | Order check: size of MEMORY.md, every note is in an index, no index line without a file, no broken `[[links]]`, no identical notes; skill sizes. Exit code 1 on findings. `--pairs` - similar note pairs to compare by eye. `--compat` - Claude Code version and a check of the memory directory naming rule |
| `memory-find words` | Search over the memory in a fraction of a second, no model: top notes with description and matching lines, plus open tasks. Words are matched without their ending, Russian or English (modems finds modem) |
| `memory-stale <area>` | Which notes of an area have not been checked against reality for a long time |
| `memory-new name ...` | A new note in one command: the file with its header, a line in the area index, a `memory-lint` run. The note text comes from stdin |
| `memory-find-hook` | Hook: on the first message of a session it suggests matching notes to the agent |
| `rules-check` | One hook for three events. PreCompact: a manual `/compact` is stopped if 3 messages from the person have passed since the last write to memory. PreToolUse and Stop: your own text rules from `rules-check.json` (forbidden text in a file, a command, the answer). `--unsaved log` prints the number of unsaved messages for a status line |
| `hooks/precompact-hint.sh` | PreCompact hook: instructions on what to keep in the summary when the conversation is compacted |
| `skills-rotate` | Removes skills not called for 14 days from the session list (`--apply`), brings one back with `--back NAME`. A call is Skill from the model, a `/name` command from a person, or a read of the skill file |
| `memory-sync` | Collects into git (`~/agent-brain`) the memory of registered projects, skills, hooks and the hooks section of settings.json (for a `--project` install: its `.claude/hooks`, CLAUDE.md and hooks from settings.local.json); cuts out files that look like keys and passwords; only its own paths go into the commit and the check; distributes copies with a plain push (no `--force`); any error is exit code 1 and a line in the log |
| `guard-bash.py` | Hook before every Bash command: blocks what you have forbidden (rules in `guard-rules.json`). A safety catch against accidents, not access control - see below |

## Installation

Requirements: Linux (tested in CI on Ubuntu 22.04 and 24.04), Python 3.9+, git, rsync; flock if present.
Timers are systemd.

```bash
git clone https://github.com/cjgun/agent-memory-kit.git
cd agent-memory-kit
./install.sh --dry-run               # first see what would change
./install.sh                         # for the project in the home directory, user settings
./install.sh --project ~/work/site   # for this project only
./install.sh --timers                # plus systemd timers: memory-sync every 10 minutes, skills-rotate daily
```

What is touched:

| | without `--project` | with `--project <dir>` |
|---|---|---|
| memory | `~/.claude/projects/<slug>/memory` | `~/.claude/projects/<project slug>/memory` |
| block in CLAUDE.md | `~/.claude/CLAUDE.md` | `<dir>/.claude/CLAUDE.md` |
| hooks (registration) | `~/.claude/settings.json` - all projects | `<dir>/.claude/settings.local.json` |
| guard-bash and rules | `~/.claude/hooks/` | `<dir>/.claude/hooks/` |
| commands | `~/.local/bin` | `~/.local/bin` (shared) |
| list for memory-sync | `~/.config/agent-memory-kit/projects` | same file, a line for the project |

The installer overwrites nothing that exists: a file with the same name and different content is
skipped with a warning; `--force` replaces it (the old one stays next to it as `.bak-<date>`).
CLAUDE.md and settings are appended to, with a copy of settings next to it. Running it again is safe,
and it ends with a list of what changed. `--no-settings` leaves settings alone
(hook example: `examples/settings-hooks.json`).

The commands pick the memory directory by the project being worked on: `MEM_DIR` from the environment
if set, otherwise the Claude Code memory for `CLAUDE_PROJECT_DIR` or the current directory.
Outside a project with memory a command refuses instead of taking someone else's memory; `MEM_DIR`
without MEMORY.md is also a refusal, not "nothing found".

Claude Code keeps memory by the git repository root: for a subdirectory it is the root, for a git
worktree it is the main repository (checked on 2.1.332), outside git it is the directory itself.
The installer and the commands do the same: `./install.sh --project repo/sub` installs memory for
`repo` (and says so), while the hook, rules and CLAUDE.md go to `repo/sub/.claude`.

Claude Code builds the memory directory name from the path, replacing everything except letters and
digits with a hyphen: `~/work/project-alpha` and `~/work/project_alpha` get the same memory
directory, and Claude Code itself would show both projects one memory. The installer writes the
owner of the memory into `.project-path`, refuses to install a second such project, and the kit
commands there do not take the other project's memory - such a directory has to be renamed.

After installation:
1. Write your own rules and prohibitions into `MEMORY.md` - this is the main thing the agent will remember.
2. Replace the examples in `~/.claude/hooks/guard-rules.json` with your own prohibitions (production database, other people's servers).
3. Rename `area-example` to your topics. From there the agent fills the memory as it works.
4. For copies on another machine put a git address into `BRAIN_REMOTES` (`~/.config/agent-memory-kit/env`).
   Use a separate repository of your own for the copy: if it holds a different history, memory-sync
   refuses and writes an error to the log (`~/.cache/agent-memory-kit/memory-sync.log`) instead of overwriting it.

Testing the kit in a clean HOME: `tests/check.sh "$PWD" "$(mktemp -d)"`. The same checks run in
GitHub Actions on every push (Ubuntu 22.04 and 24.04).

The functions shared by the commands (where Claude Code keeps a project's memory) live in
`memkit_common.py` next to the commands in `~/.local/bin`; a command without it says the kit
must be reinstalled.

## Restoring from a copy

On a new machine (or after losing `~/.claude`):

```bash
git clone ssh://backup-host/srv/agent-brain ~/agent-brain    # or a copy that is already there
B=~/agent-brain; ls $B/memory                                 # memory directories by project slug
mkdir -p ~/.claude/projects/<slug>/memory                     # or the autoMemoryDirectory path;
                                                              # memory first, installer second:
rsync -a $B/memory/<slug>/ ~/.claude/projects/<slug>/memory/  # for every project
rsync -a $B/skills/on/ ~/.claude/skills/; rsync -a $B/skills/off/ ~/.claude/skills-off/
cp $B/setup/CLAUDE.md ~/.claude/CLAUDE.md                     # if the block is your own, not the template
rsync -a $B/setup/hooks/ ~/.claude/hooks/                     # guard-rules.json with your rules
# a project installed with --project: its hook, rules and CLAUDE.md
rsync -a --exclude='settings.local*' $B/setup/projects/<slug>/ <project>/.claude/
cd agent-memory-kit && ./install.sh                           # commands, hook, hook registration
./install.sh --project <project>                              # for every --project install
```

- The installer goes after the memory: it does not put the template onto existing memory
  ("memory already exists, not touching"). Run first, it would mix template example files into your memory.
- The slug is the project path with everything except letters and digits replaced by a hyphen.
  A project in a different place on the new machine has a different slug: copy the memory into the
  directory of the new slug and fix `.project-path` in it.
- Files listed in `SECRETS-REMOVED.md` did not get into the copy - restore them from the source.
- `~/.claude/skills/synced` (account skills) does not go into the copy: Claude Code downloads them itself.
- A symlinked skill is restored as a symlink: the target must be in place (or collect with `SYNC_COPY_LINKS=1`).
- The whole `settings.json` is in the copy only with `SYNC_FULL_SETTINGS=1`; by default `install.sh`
  registers the hooks again.

The procedure is covered by a test (`tests/check.sh`, section 10): copy, restore into a clean HOME,
compare with the original.

## Compatibility with Claude Code

The memory directory is chosen, in order of precedence, by `MEM_DIR` (environment, for the commands),
by the documented `autoMemoryDirectory` setting, by the documented `CLAUDE_CONFIG_DIR` and
`CLAUDE_CODE_PROJECT_DIR_NAME` variables, and only then by the project directory name rule (slug).
The slug rule is documented for session logs, which is why it is a fallback: if Claude Code changes it,
memory is still found through the setting.

Not promised by the documentation, held up by reading the code: the session log format (used by
`skills-rotate`, `rules-check` and the name check), the `name`/`description` fields of a note header, the git root for
memory (two documentation pages disagree), and background memory consolidation. Details are in
"What Claude Code does with memory on its own". The kit was checked on versions 2.1.332 and 2.1.333.
After updating Claude Code:

```bash
memory-lint --compat      # version, where the memory directory came from, name-rule check, trap settings
memory-find --selftest
```

`--compat` first says where the memory directory came from and whether settings get in the way
(`autoMemoryEnabled=false`, `permissions.blockReadsOutsideWorkingDirectories` with a repository-supplied
setting, broken JSON in a settings file); it then takes the directories in `~/.claude/projects`, reads from a session log where the session
started, and compares the directory name with its own calculation. If none match, the exit code is 1
with the line «ПРАВИЛО ИМЁН НЕ СХОДИТСЯ» (the naming rule does not match); the "no memory" refusal of
any command gives the same hint. The installer shows this check at the end.

## What Claude Code does with memory on its own

This section is split on purpose: **documented** behaviour and behaviour taken from the **code**, which may
change in any release. Both parts were checked with live sessions on 2.1.332-2.1.333, but neither comes with
a promise of stability: Claude Code's documentation makes no such promise anywhere.

### Documented by Claude Code

- **Memory directory** - `~/.claude/projects/<project>/memory/`, `MEMORY.md` is loaded at session start.
  The limit for `MEMORY.md` is 200 lines or 25 KB; other notes are read on demand. All subdirectories of one
  git repository share a single memory directory.
- **`autoMemoryDirectory`** - a documented setting that puts memory in a directory of your choice. It is read
  from any scope (`~/.claude/settings.json`, `.claude/settings.json`, `.claude/settings.local.json`, policy);
  the value must be an absolute path or start with `~/`. The kit commands read it (`memory-lint --compat`
  shows where the directory came from), and the directory-name rule became a fallback rather than the only way.
- **`CLAUDE_CONFIG_DIR`** and **`CLAUDE_CODE_PROJECT_DIR_NAME`** (honored only together with the first) - documented variables for the projects base
  directory and the project directory name. The kit reads them too.
- **`autoMemoryEnabled`** and `CLAUDE_CODE_DISABLE_AUTO_MEMORY` switch auto memory off. When it is off the kit
  says so plainly: notes would land in files nobody loads.
- **Rules** in `~/.claude/rules/*.md` load at the start of every session, in any directory, after compaction and
  in subagents, and they do not have the 25 KB / 200 line limit of `MEMORY.md`. With many rules, move the rules
  section there and keep `MEMORY.md` as an index.
- **Hooks**: `PreCompact` (manual and automatic compaction, exit code 2 blocks), `UserPromptSubmit`, `PreToolUse`
  with code 2; the `"onFailure": "block"` field is documented since 2.1.295. The kit installs all three.
  After `/compact`, CLAUDE.md, `~/.claude/rules/*.md` and `MEMORY.md` are re-read from disk, while anything said
  only in the conversation survives only in the summary - that is why `precompact-hint.sh` adds its own
  instructions to the summary (its text is an example, replace it; the installer does not overwrite it).
- **Trust in repository settings.** `autoMemoryDirectory` coming from project settings is honoured under the same
  workspace trust rule as hooks, and with `permissions.blockReadsOutsideWorkingDirectories` enabled a directory
  chosen by repository settings is neither read nor written. `memory-lint --compat` warns about this.

### Taken from the code: may change

Here the kit relies on reading the code plus live sessions, not on a document. A Claude Code update can change
this - after an update run `memory-lint --compat` and one live session.

- **Session log format** (`.jsonl` in the project directory). The documentation calls the format internal and
  subject to change between versions. `skills-rotate` (was a skill ever invoked) and the name-rule check in
  `--compat` rely on it.
- **Project directory name rule**: everything except letters and digits becomes a hyphen, names longer than
  200 characters are truncated with a hash. Documented for session logs, not stated separately for memory;
  it is now the fallback when `autoMemoryDirectory` and `CLAUDE_CODE_PROJECT_DIR_NAME` are unset.
- **Note header.** When the agent writes a note through Write or Edit, Claude Code edits its header itself:
  quotes `description`, moves `type` under `metadata`, adds `node_type`, `originSessionId`, `modified`.
  Only `type` and `modified` are documented; `name` and `description` are the kit's own fields, described by
  the code rather than by the documentation.
- **Git root for memory.** Two documentation pages disagree: one says the repository root, the other the working
  directory. The kit takes the repository root (the main one for worktrees), verified live.
- **Background consolidation (auto-dream).** The code contains a background agent that once a day re-reads past
  sessions and rewrites the memory: `MEMORY.md` becomes index lines only (`- [Title](file.md) - note`), content
  moves out of the index, outdated things are deleted (it may delete `.md` files in the memory directory).
  None of this is in the documentation; it is switched on by the Anthropic server (a flag in `~/.claude.json`,
  `cachedGrowthBookFeatures.tengu_onyx_plover`), and `"autoDreamEnabled": false` in `~/.claude/settings.json`
  forbids it. Rules written directly in `MEMORY.md` fall under that cleanup - either switch it off or keep the
  rules in `~/.claude/rules/`. A sign that it already ran: a `.consolidate-lock` file in the memory directory.
  The git copy (`memory-sync`) is the way to roll back.
- **Note selection and writing after a turn.** The same code selects up to five notes per turn by the
  `description` field and writes notes in the background after a turn; both are switched on by the server. Hence
  the kit's requirement: every note has a meaningful `description` (`memory-lint` checks it).
- **The scratchpad directory.** Claude Code does not load CLAUDE.md and `rules` from a session's temporary
  directory (`.../scratchpad/...`). When trying the kit in a separate HOME, use an ordinary directory.

## The working routine that keeps the memory alive

The installer appends a block about this to CLAUDE.md (user or project) and example rules to `MEMORY.md`:

- Start of a task - `memory-find` with the words of the task; entering a topic - the area index and `memory-stale`.
- A lesson, a decision, a pitfall goes into a note right away, not at the end: what is not written down
  is lost on `/compact` and `/clear`. A new note is one command: `memory-new`.
- The word "итог" ("wrap up") closes the work: what was done goes into a note, what is open goes as a
  line into `open-<topic>.md`, then `memory-lint`.
- Checked a fact with a command - `verified` in the note. A retelling without a check is not a fact.
- Secrets are not written into memory - only the path to the secret file; `memory-sync` checks this once
  more (known key formats, a password in a URL, an assignment after the words password, token and the
  Russian words for password, token, secret, key, including forms like "password for the database: ...").

## Rules checked by a machine

A rule in CLAUDE.md holds only as long as the agent remembers it. The longer the conversation, the worse
that works, and it is worst right before compaction, when the work is not written down yet. `rules-check`
moves such rules from text into a hook.

**Write to memory before compaction.** The hook counts, from the session log, the person's messages since
the last write to memory. At three, a manual `/compact` is stopped with an explanation. The person asks the
agent to write down what was done and repeats `/compact`. If there is nothing to write (a conversation of
questions), the agent leaves a mark with `rules-check --nothing-to-save "why"` and the stop is lifted; the
mark goes to the hit log. Automatic compaction is not stopped: no person started it, and refusing there
would mean losing the conversation. The threshold is `max_turns_without_note` in `rules-check.json`; 0 turns it off.

A write to memory is: Write or Edit of a file in the memory directory, the `memory-new` command, the
`--nothing-to-save` mark, or a Bash command that writes to a memory file.

**Your own text rules.** `rules-check.json` (next to `guard-rules.json`) holds a list: a regular expression,
what to tell the agent, and where to look: `file` (new text of Write and Edit), `command` (a Bash command),
`answer` (the final answer, code blocks excluded). A violation in a file or command is blocked before it
runs; an answer with a violation is returned to the agent once to fix. The kit ships two examples, both disabled.

```json
{"why": "a diff in the answer - describe changes in words", "pattern": "(?m)^@@ .* @@", "where": ["answer"]}
```

**The hit log** is `~/.cache/agent-memory-kit/rules-check.log`. It shows which rules work and which have
never fired. A rule a machine cannot check stays in CLAUDE.md; one it can check is worth moving here.

**Status line.** `rules-check --unsaved <path to the session log>` prints the number of messages without a
write to memory; it reads only what was appended since the last call. Claude Code passes the log path to
the status line command in the `transcript_path` field.

What the hook does not do: it does not block work when it fails itself or when `rules-check.json` has an
error (`rules-check --check-config` and `memory-lint` show the error); it does not see a write to memory
made from inside a script; it relies on the session log format, which Claude Code calls internal - after
updating Claude Code run `rules-check --selftest` and one `/compact`. The hook's messages are in Russian.

## What the kit does not do

- It does not use a model and does not pay for tokens: everything is Python and bash scripts.
- It does not send memory outside: git copies go only to the addresses you specified.
- It does not isolate the agent. `guard-bash` is a safety catch against an accidental dangerous command,
  not access control:
  - it sees only the text of the Bash command: a call from inside a script, other tools (Write, Edit)
    and a string assembled from parts go past it;
  - the agent can technically put the `# owner-ok: <what>` mark itself; it is written to the log
    (`~/.cache/agent-memory-kit/guard-bash.log`, mode 600, another path - `GUARD_LOG`), and the rule
    "only after the person's word" rests on the instruction. Switch the marks off with
    `"allow_owner_ok": false` in `guard-rules.json`;
  - an error in `guard-rules.json` (including a wrong field type), bad input or a failure of the hook
    itself blocks the command with code 2 instead of letting it through;
  - if the hook did not start at all (no python3, timeout), Claude Code by default runs the command.
    The installer sets `"onFailure": "block"` on the hook - then such an error blocks the command
    (checked on Claude Code 2.1.332: a hook exiting with code 1 lets the command through without this
    field and blocks it with it);
  - the rules are regular expressions over the command text; the examples in `guard-rules.json` catch
    the usual spellings (`rm -rf /`, `rm -r -f /`, `(cd x && rm -rf ~)`, `cd / && rm -rf *`,
    `rm -rf /home/name`, `git push +main`, `--force-with-lease`, `git push -f` without a named branch),
    but not variables, scripts and strings assembled from parts;
  - `"per_command": true` in a rule means the patterns must match within one simple command, not anywhere
    in the line: `rm -rf dist && git push origin main` is not a forced push;
  - a command that only reads (grep, cat, head, tail, wc without `|`, `;`, `&`, `<`, `>`, `$`) is not
    checked by the rules: otherwise `grep "rm -rf /" src` would be blocked. Give a prohibition on reading
    (secret files, keys) `"also_reads": true`, otherwise `cat .env` goes past it. The shortcut does not
    cover sed and rg: they can execute and write;
  - the log gets the command text up to 300 characters: a password written right in the command ends up
    there. The log lives in the home directory, not next to the hook, so that it does not get into the project's git.

  The real prohibition is system permissions: a separate user, no keys and no access to what must not be touched.
- It does not clean git history. If a key already got into past commits, memory-sync cuts the file out of
  the following ones and marks "was in history" in `SECRETS-REMOVED.md`; clean old commits separately
  (`git filter-repo`) and rotate the key itself.
- By default it does not put the whole `settings.json` into git (only the hooks section,
  `SYNC_FULL_SETTINGS=1` for all of it) nor the content of symlinked skills (`SYNC_COPY_LINKS=1` to include it).

## Upgrading from the first version (24d2cbd)

- Memory in `~/agent-brain` is now per project: `memory/<slug>/`. The `MEM_DIR` line in
  `~/.config/agent-memory-kit/env` is no longer read; projects for memory-sync are in
  `~/.config/agent-memory-kit/projects` (one line per memory directory, a repeated `./install.sh` adds it).
- Update the commands and the hook: `./install.sh --force` (old ones stay next to them as `.bak-<date>`).
  The installer itself moves `MEM_DIR` from `env` into the project list and comments the line out.
- The first version registered hooks in `~/.claude/settings.json` on any install. If you now install with
  `--project`, remove them: `./install.sh --project <dir> --remove-global-hooks` (the installer warns
  about it). Without `--project` the hooks stay in `~/.claude/settings.json` and are updated in place.
- The flat memory copy of the first version (`memory/*.md` in `~/agent-brain`) leaves the next commit
  by itself; it stays in git history.

## License

MIT, see LICENSE.
