#!/usr/bin/env bash
# install.sh - установить agent-memory-kit для Claude Code.
#
#   ./install.sh                       память для проекта в домашнем каталоге
#   ./install.sh --project /path/proj  память для другого рабочего каталога
#   ./install.sh --no-settings         не трогать ~/.claude/settings.json (хуки - руками)
#   ./install.sh --timers              включить таймеры systemd --user (memory-sync, skills-rotate)
#
# Ничего существующего не перезаписывает: память, CLAUDE.md и правила хука
# создаются, только если их нет; settings.json дополняется, копия - settings.json.bak-<дата>.
# Повторный запуск безопасен.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT="$HOME"
SETTINGS=1
TIMERS=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --project) PROJECT="$(cd "$2" && pwd)"; shift 2 ;;
    --no-settings) SETTINGS=0; shift ;;
    --timers) TIMERS=1; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "неизвестный ключ: $1" >&2; exit 2 ;;
  esac
done

for c in python3 git rsync flock; do
  command -v "$c" >/dev/null || { echo "нужен $c" >&2; exit 1; }
done
python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' || { echo "нужен python3 3.9+" >&2; exit 1; }

BIN="$HOME/.local/bin"
CL="$HOME/.claude"
# Claude Code хранит авто-память проекта в ~/.claude/projects/<путь, где не буквы и цифры - дефисы>/memory
SLUG="$(printf '%s' "$PROJECT" | sed 's/[^A-Za-z0-9]/-/g')"
MEM="$CL/projects/$SLUG/memory"
CFG_DIR="$HOME/.config/agent-memory-kit"
STAMP="$(date +%Y%m%d-%H%M%S)"

say() { printf '  %s\n' "$*"; }
echo "agent-memory-kit: проект $PROJECT"

# 1. команды
mkdir -p "$BIN"
for f in "$HERE"/bin/*; do install -m 755 "$f" "$BIN/"; done
say "команды -> $BIN: $(ls "$HERE/bin" | tr '\n' ' ')"
case ":$PATH:" in *":$BIN:"*) ;; *) say "ВНИМАНИЕ: $BIN нет в PATH - добавьте в ~/.bashrc: export PATH=\"\$HOME/.local/bin:\$PATH\"" ;; esac

# 2. настройки набора
mkdir -p "$CFG_DIR"
if [[ ! -f "$CFG_DIR/env" ]]; then
  cat >"$CFG_DIR/env" <<EOF
# agent-memory-kit
MEM_DIR="$MEM"
BRAIN_DIR="\$HOME/agent-brain"
# адреса git для копий через пробел, например "ssh://backup-host/srv/agent-brain"
BRAIN_REMOTES=""
EOF
  say "настройки -> $CFG_DIR/env"
else
  say "настройки уже есть, не трогаю: $CFG_DIR/env"
fi

# 3. память
mkdir -p "$MEM"
if [[ ! -f "$MEM/MEMORY.md" ]]; then
  for f in "$HERE"/templates/memory/*; do [[ -e "$MEM/${f##*/}" ]] || cp "$f" "$MEM/"; done
  say "память создана из шаблона -> $MEM"
else
  [[ -e "$MEM/_aliases.json" ]] || cp "$HERE/templates/memory/_aliases.json" "$MEM/"
  say "память уже есть, не трогаю: $MEM/MEMORY.md"
fi

# 4. хук и правила
mkdir -p "$CL/hooks" "$CL/skills"
install -m 755 "$HERE/hooks/guard-bash.py" "$CL/hooks/guard-bash.py"
if [[ ! -f "$CL/hooks/guard-rules.json" ]]; then
  cp "$HERE/hooks/guard-rules.json" "$CL/hooks/"
  say "хук guard-bash и правила-примеры -> $CL/hooks (замените примеры своими)"
else
  say "хук обновлён, правила уже есть, не трогаю: $CL/hooks/guard-rules.json"
fi
if [[ -z "$(ls -A "$CL/skills")" ]]; then   # пример навыка - только в пустой каталог
  mkdir -p "$CL/skills/example-skill"; cp "$HERE/templates/skill/SKILL.md" "$CL/skills/example-skill/"
  say "пример навыка -> $CL/skills/example-skill"
fi

# 5. CLAUDE.md: блок набора, если его ещё нет
touch "$CL/CLAUDE.md"
if ! grep -q '<!-- agent-memory-kit -->' "$CL/CLAUDE.md"; then
  { [[ -s "$CL/CLAUDE.md" ]] && echo; cat "$HERE/templates/CLAUDE.md"; } >>"$CL/CLAUDE.md"
  say "блок про память дописан в $CL/CLAUDE.md"
else
  say "блок про память в CLAUDE.md уже есть"
fi

# 6. settings.json: хуки, без дублей
if [[ $SETTINGS -eq 1 ]]; then
  [[ -f "$CL/settings.json" ]] && cp "$CL/settings.json" "$CL/settings.json.bak-$STAMP"
  python3 - "$CL/settings.json" "$CL/hooks/guard-bash.py" "$BIN/memory-find-hook" <<'PY'
import json, os, sys
path, guard, finder = sys.argv[1:4]
s = json.load(open(path)) if os.path.exists(path) and os.path.getsize(path) else {}
hooks = s.setdefault("hooks", {})
want = {
    "PreToolUse": {"matcher": "Bash", "hooks": [{"type": "command", "command": "python3 " + guard, "timeout": 10}]},
    "UserPromptSubmit": {"hooks": [{"type": "command", "command": finder, "timeout": 10}]},
}
added = []
for event, entry in want.items():
    lst = hooks.setdefault(event, [])
    cmd = entry["hooks"][0]["command"]
    if not any(h.get("command") == cmd for e in lst for h in e.get("hooks", [])):
        lst.append(entry); added.append(event)
json.dump(s, open(path, "w"), ensure_ascii=False, indent=2)
print("  settings.json: добавлены хуки " + ", ".join(added) if added else "  settings.json: хуки уже были")
PY
else
  say "settings.json не трогаю; пример хуков - examples/settings-hooks.json"
fi

# 7. таймеры
if [[ $TIMERS -eq 1 ]]; then
  UD="$HOME/.config/systemd/user"; mkdir -p "$UD"
  cp "$HERE"/examples/*.service "$HERE"/examples/*.timer "$UD/"
  systemctl --user daemon-reload && systemctl --user enable --now memory-sync.timer skills-rotate.timer \
    && say "таймеры включены: memory-sync (10 мин), skills-rotate (сутки)" \
    || say "systemd --user недоступен: запускайте memory-sync из cron"
fi

echo
PATH="$BIN:$PATH" MEM_DIR="$MEM" "$BIN/memory-lint" || true
echo
echo "Готово. Дальше: откройте $MEM/MEMORY.md, впишите свои правила и области; память"
echo "наполняется по ходу работы. Проверка после правок - memory-lint."
