#!/usr/bin/env bash
# install.sh - установить agent-memory-kit для Claude Code.
#
#   ./install.sh                       для проекта в домашнем каталоге (настройки пользователя)
#   ./install.sh --project /path/proj  только для этого проекта (см. ниже, что затрагивается)
#   ./install.sh --no-settings         не трогать settings.json (хуки - руками, examples/settings-hooks.json)
#   ./install.sh --timers              включить таймеры systemd --user (memory-sync, skills-rotate)
#   ./install.sh --force               заменить уже стоящие команды и хук (старые - рядом, .bak-<дата>)
#   ./install.sh --dry-run             только показать, что будет сделано
#
# Без --project: ~/.claude/CLAUDE.md, ~/.claude/settings.json, ~/.claude/hooks - для всех проектов.
# С --project:   <проект>/.claude/CLAUDE.md, <проект>/.claude/settings.local.json,
#                <проект>/.claude/hooks - только этот проект; из общего - команды в
#                ~/.local/bin и строка в ~/.config/agent-memory-kit/projects.
# Память всегда - ~/.claude/projects/<слаг проекта>/memory, там её ищет Claude Code.
#
# Ничего существующего не перезаписывает: файл с тем же именем и другим содержимым
# пропускается с предупреждением (замена - только с --force); CLAUDE.md и settings
# дополняются, копия settings - рядом, .bak-<дата>. Повторный запуск безопасен.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT=""
SETTINGS=1
TIMERS=0
FORCE=0
DRY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --project) PROJECT="$(cd "$2" && pwd)"; shift 2 ;;
    --no-settings) SETTINGS=0; shift ;;
    --timers) TIMERS=1; shift ;;
    --force) FORCE=1; shift ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "неизвестный ключ: $1" >&2; exit 2 ;;
  esac
done

for c in python3 git rsync flock; do
  command -v "$c" >/dev/null || { echo "нужен $c" >&2; exit 1; }
done
python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' || { echo "нужен python3 3.9+" >&2; exit 1; }

BIN="$HOME/.local/bin"
CL="$HOME/.claude"
if [[ -n "$PROJECT" ]]; then
  SCOPE="$PROJECT/.claude"; SETTINGS_FILE="$SCOPE/settings.local.json"
else
  PROJECT="$HOME"; SCOPE="$CL"; SETTINGS_FILE="$CL/settings.json"
fi
# Claude Code хранит авто-память проекта в ~/.claude/projects/<путь, где не буквы и цифры - дефисы>/memory
SLUG="$(printf '%s' "$PROJECT" | sed 's/[^A-Za-z0-9]/-/g')"
MEM="$CL/projects/$SLUG/memory"
CFG_DIR="$HOME/.config/agent-memory-kit"
STAMP="$(date +%Y%m%d-%H%M%S)"
CHANGED=()

say() { printf '  %s\n' "$*"; }
run() { if [[ $DRY -eq 1 ]]; then say "[проба] $*"; else "$@"; fi; }
mark() { CHANGED+=("$1"); }

# put SRC DST MODE: поставить файл, не затирая чужое
put() {
  local src="$1" dst="$2" mode="$3"
  if [[ -e "$dst" ]]; then
    if cmp -s "$src" "$dst"; then return 0; fi
    if [[ $FORCE -eq 0 ]]; then
      say "ПРОПУСК: $dst уже есть и отличается (заменить - --force)"; return 0
    fi
    run cp -p "$dst" "$dst.bak-$STAMP"
  fi
  run mkdir -p "$(dirname "$dst")"
  run install -m "$mode" "$src" "$dst"
  mark "$dst"
}

echo "agent-memory-kit: проект $PROJECT, настройки в $SCOPE$([[ $DRY -eq 1 ]] && echo ', ПРОБА: ничего не меняю')"

# 1. команды
for f in "$HERE"/bin/*; do [[ -f "$f" ]] && put "$f" "$BIN/${f##*/}" 755; done
case ":$PATH:" in *":$BIN:"*) ;; *) say "ВНИМАНИЕ: $BIN нет в PATH - добавьте в ~/.bashrc: export PATH=\"\$HOME/.local/bin:\$PATH\"" ;; esac

# 2. настройки набора и список проектов для memory-sync
if [[ ! -f "$CFG_DIR/env" ]]; then
  if [[ $DRY -eq 0 ]]; then
    mkdir -p "$CFG_DIR"
    cat >"$CFG_DIR/env" <<'EOF'
# agent-memory-kit
# Каталог памяти команды берут по проекту, в котором идёт работа; MEM_DIR здесь не задаётся.
BRAIN_DIR="$HOME/agent-brain"
# адреса git для копий через пробел - только свой отдельный репозиторий под копию,
# например "ssh://backup-host/srv/agent-brain"
BRAIN_REMOTES=""
EOF
  fi
  mark "$CFG_DIR/env"
fi
if ! grep -qxF "$MEM" "$CFG_DIR/projects" 2>/dev/null; then
  [[ $DRY -eq 0 ]] && { mkdir -p "$CFG_DIR"; echo "$MEM" >>"$CFG_DIR/projects"; }
  mark "$CFG_DIR/projects (+ строка проекта)"
fi

# 3. память
if [[ ! -f "$MEM/MEMORY.md" ]]; then
  run mkdir -p "$MEM"
  for f in "$HERE"/templates/memory/*; do [[ -e "$MEM/${f##*/}" ]] || run cp "$f" "$MEM/"; done
  mark "$MEM (из шаблона)"
else
  [[ -e "$MEM/_aliases.json" ]] || { run cp "$HERE/templates/memory/_aliases.json" "$MEM/"; mark "$MEM/_aliases.json"; }
  say "память уже есть, не трогаю: $MEM/MEMORY.md"
fi

# 4. хук и правила
put "$HERE/hooks/guard-bash.py" "$SCOPE/hooks/guard-bash.py" 755
if [[ ! -f "$SCOPE/hooks/guard-rules.json" ]]; then
  run cp "$HERE/hooks/guard-rules.json" "$SCOPE/hooks/"
  mark "$SCOPE/hooks/guard-rules.json (примеры - замените своими)"
fi
if [[ "$SCOPE" == "$CL" && -z "$(ls -A "$CL/skills" 2>/dev/null)" ]]; then   # пример навыка - только в пустой каталог
  run mkdir -p "$CL/skills/example-skill"; run cp "$HERE/templates/skill/SKILL.md" "$CL/skills/example-skill/"
  mark "$CL/skills/example-skill"
fi

# 5. CLAUDE.md: блок набора, если его ещё нет
if ! grep -q '<!-- agent-memory-kit -->' "$SCOPE/CLAUDE.md" 2>/dev/null; then
  if [[ $DRY -eq 0 ]]; then
    mkdir -p "$SCOPE"; touch "$SCOPE/CLAUDE.md"
    { [[ -s "$SCOPE/CLAUDE.md" ]] && echo; cat "$HERE/templates/CLAUDE.md"; } >>"$SCOPE/CLAUDE.md"
  fi
  mark "$SCOPE/CLAUDE.md (+ блок про память)"
fi

# 6. settings: хуки, без дублей
if [[ $SETTINGS -eq 1 ]]; then
  add=$(python3 - "$SETTINGS_FILE" "$SCOPE/hooks/guard-bash.py" "$BIN/memory-find-hook" "$DRY" "$STAMP" <<'PY'
import json, os, shlex, shutil, sys
path, guard, finder, dry, stamp = sys.argv[1:6]
s = json.load(open(path)) if os.path.exists(path) and os.path.getsize(path) else {}
hooks = s.setdefault("hooks", {})
# Команду хука Claude Code запускает через оболочку: путь с пробелом - в кавычках
# (иначе guard-bash падает с кодом 2 и блокирует все команды Bash).
want = {
    "PreToolUse": ("Bash", "python3 " + shlex.quote(guard), "python3 " + guard),
    "UserPromptSubmit": (None, shlex.quote(finder), finder),
}
added = []
for event, (matcher, cmd, old) in want.items():
    lst = hooks.setdefault(event, [])
    if old != cmd:   # запись прошлой версии без кавычек не работала - убрать
        for e in lst:
            e["hooks"] = [h for h in e.get("hooks", []) if h.get("command") != old]
        lst[:] = [e for e in lst if e.get("hooks")]
    if not any(h.get("command") == cmd for e in lst for h in e.get("hooks", [])):
        entry = {"hooks": [{"type": "command", "command": cmd, "timeout": 10}]}
        if matcher:
            entry = {"matcher": matcher, **entry}
        lst.append(entry); added.append(event)
if added and dry != "1":
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if os.path.exists(path):
        shutil.copy2(path, path + ".bak-" + stamp)
    json.dump(s, open(path, "w"), ensure_ascii=False, indent=2)
print(" ".join(added))
PY
)
  if [[ -n "$add" ]]; then
    mark "$SETTINGS_FILE (+ хуки $add)"
  fi
else
  say "settings не трогаю; пример хуков - examples/settings-hooks.json"
fi

# 7. таймеры
if [[ $TIMERS -eq 1 ]]; then
  UD="$HOME/.config/systemd/user"
  for f in "$HERE"/examples/*.service "$HERE"/examples/*.timer; do put "$f" "$UD/${f##*/}" 644; done
  if [[ $DRY -eq 0 ]]; then
    systemctl --user daemon-reload && systemctl --user enable --now memory-sync.timer skills-rotate.timer \
      && say "таймеры включены: memory-sync (10 мин), skills-rotate (сутки)" \
      || say "systemd --user недоступен: запускайте memory-sync из cron"
  fi
fi

echo
if [[ ${#CHANGED[@]} -eq 0 ]]; then echo "Изменений нет."; else
  echo "$([[ $DRY -eq 1 ]] && echo 'Будет изменено' || echo 'Изменено'):"; printf '  %s\n' "${CHANGED[@]}"; fi
[[ $DRY -eq 1 ]] && exit 0

echo
PATH="$BIN:$PATH" MEM_DIR="$MEM" "$BIN/memory-lint" || true
echo
echo "Готово. Дальше: откройте $MEM/MEMORY.md, впишите свои правила и области; память"
echo "наполняется по ходу работы. Проверка после правок - memory-lint."
