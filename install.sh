#!/usr/bin/env bash
# install.sh - установить agent-memory-kit для Claude Code.
#
#   ./install.sh                       для проекта в домашнем каталоге (настройки пользователя)
#   ./install.sh --project /path/proj  только для этого проекта (см. ниже, что затрагивается)
#   ./install.sh --no-settings         не трогать settings.json (хуки - руками, examples/settings-hooks.json)
#   ./install.sh --timers              включить таймеры systemd --user (memory-sync, skills-rotate)
#   ./install.sh --force               заменить уже стоящие команды и хук (старые - рядом, .bak-<дата>)
#   ./install.sh --dry-run             только показать, что будет сделано
#   ./install.sh --remove-global-hooks убрать хуки набора из ~/.claude/settings.json
#                                      (их ставила первая версия при любой установке)
#
# Без --project: ~/.claude/CLAUDE.md, ~/.claude/settings.json, ~/.claude/hooks - для всех проектов.
# С --project:   <проект>/.claude/CLAUDE.md, <проект>/.claude/settings.local.json,
#                <проект>/.claude/hooks - только этот проект; из общего - команды в
#                ~/.local/bin и строка в ~/.config/agent-memory-kit/projects.
# Память всегда - ~/.claude/projects/<слаг проекта>/memory, там её ищет Claude Code.
# Каталог внутри git-репозитория: память - по корню репозитория (так считает Claude Code).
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
RMGLOBAL=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --project) PROJECT="$(cd "$2" && pwd -P)"; shift 2 ;;   # реальный путь: так считает Claude Code
    --no-settings) SETTINGS=0; shift ;;
    --timers) TIMERS=1; shift ;;
    --force) FORCE=1; shift ;;
    --dry-run) DRY=1; shift ;;
    --remove-global-hooks) RMGLOBAL=1; shift ;;
    -h|--help) sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "$0"; exit 0 ;;
    *) echo "неизвестный ключ: $1" >&2; exit 2 ;;
  esac
done

for c in python3 git rsync; do
  command -v "$c" >/dev/null || { echo "нужен $c" >&2; exit 1; }
done
python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' || { echo "нужен python3 3.9+" >&2; exit 1; }
# Набор проверяется только на Linux. На другой системе не отказываем (код общий для POSIX),
# но и не обещаем: молчаливая поломка хуже строчки в stderr.
if [[ "$(uname -s 2>/dev/null)" != Linux ]]; then
  echo "agent-memory-kit: набор рассчитан на Linux и проверяется только там; на $(uname -s 2>/dev/null) не гарантируется" >&2
fi

BIN="$HOME/.local/bin"
CL="$HOME/.claude"
if [[ -n "$PROJECT" ]]; then
  SCOPE="$PROJECT/.claude"; SETTINGS_FILE="$SCOPE/settings.local.json"
else
  PROJECT="$(cd "$HOME" && pwd -P)"; SCOPE="$CL"; SETTINGS_FILE="$CL/settings.json"
fi
# Claude Code хранит авто-память проекта в ~/.claude/projects/<путь, где не буквы и цифры - дефисы>/memory
# (та же функция slug, что в командах; sed не годится - зависит от локали и не знает обрезки)
# Память Claude Code держит по корню git-репозитория (у подкаталога - корень, у worktree -
# основной репозиторий; проверено на 2.1.332 и 2.1.333), вне git - по самому каталогу.
MEMROOT="$(python3 - "$PROJECT" "$HERE/bin" <<'PY'
import sys
sys.path.insert(0, sys.argv[2])
from memkit_common import git_root
print(git_root(sys.argv[1]) or sys.argv[1])
PY
)"
[[ -n "$MEMROOT" ]] || { echo "не определён корень проекта" >&2; exit 1; }
# Каталог памяти: MEM_DIR (окружение), затем документированная настройка autoMemoryDirectory,
# затем правило имени каталога (слаг). Что именно сработало - печатаем ниже: человек должен видеть,
# по документу живёт память или по правилу, которое может измениться.
PLAN="$(python3 - "$MEMROOT" "$HERE/bin" <<'PY'
import sys
sys.path.insert(0, sys.argv[2])
from memkit_common import memory_dir_plan
p = memory_dir_plan(sys.argv[1])
# разделитель \x1f, а не таб: таб - пробельный для IFS, пустые поля схлопнулись бы
print("\x1f".join([p["dir"], p["source"], p["file"] or "", (p["note"] or "").replace("\x1f", " ")]))
PY
)"
IFS=$'\x1f' read -r MEM MEMSOURCE MEMFILE MEMNOTE <<<"$PLAN"
[[ -n "$MEM" ]] || { echo "не вычислен каталог памяти проекта" >&2; exit 1; }
CFG_DIR="$HOME/.config/agent-memory-kit"
STAMP="$(date +%Y%m%d-%H%M%S)"
CHANGED=()

say() { printf '  %s\n' "$*"; }
run() { if [[ $DRY -eq 1 ]]; then say "[проба] $*"; else "$@"; fi; }
mark() { CHANGED+=("$1"); }

# Откуда взят каталог памяти - до первой записи: человек должен видеть, по документу живёт память
# (autoMemoryDirectory, CLAUDE_CONFIG_DIR) или по правилу имени каталога, которое может измениться.
case "$MEMSOURCE" in
  MEM_DIR)             say "каталог памяти: MEM_DIR из окружения" ;;
  autoMemoryDirectory) say "каталог памяти: настройка autoMemoryDirectory ($MEMFILE)" ;;
  *)                   say "каталог памяти: по правилу имени каталога проекта (слаг)" ;;
esac
[[ -n "$MEMNOTE" ]] && say "  внимание: $MEMNOTE"
if [[ "$SCOPE" == "$CL" ]]; then
  say "без --project: память - для домашнего каталога ($PROJECT) как проекта, хуки - для всех проектов;"
  say "  память своего проекта: ./install.sh --project <каталог проекта>"
fi
# add_line СТРОКА ФАЙЛ: дописать строкой, даже если в конце файла нет перевода строки
add_line() { [[ -s "$2" && -n "$(tail -c1 "$2")" ]] && echo >>"$2"; printf '%s\n' "$1" >>"$2"; }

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

# Claude Code сводит пути к слагу: project-alpha и project_alpha - один каталог памяти.
# Хозяин памяти записан в .project-path; чужую память не занимаем.
if [[ "$MEMROOT" != "$PROJECT" ]]; then
  say "ВНИМАНИЕ: $PROJECT внутри git-репозитория $MEMROOT - Claude Code держит память"
  say "  по корню репозитория, память ставится для него: $MEM"
fi
OWNER="$(cat "$MEM/.project-path" 2>/dev/null || true)"
if [[ -n "$OWNER" && "$OWNER" != "$MEMROOT" ]]; then
  echo "ОТКАЗ: память $MEM уже принадлежит проекту $OWNER - Claude Code сводит" >&2
  echo "  $MEMROOT к тому же слагу и показал бы его память. Переименуйте каталог проекта." >&2
  exit 1
fi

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
# первая версия (24d2cbd) держала единый MEM_DIR в env: его память - в список, строку - в комментарий
# значение - как его видела первая версия (source): "$HOME/..." раскрывается
OLDMEM=""
if grep -q '^MEM_DIR=' "$CFG_DIR/env" 2>/dev/null; then
  OLDMEM="$(set +u; MEM_DIR=""; source "$CFG_DIR/env" >/dev/null 2>&1; printf '%s' "$MEM_DIR")"
  [[ -n "$OLDMEM" && -f "$OLDMEM/MEMORY.md" ]] || say "ВНИМАНИЕ: MEM_DIR первой версии ($OLDMEM) - нет MEMORY.md, в список не добавлен"
fi
if [[ -n "$OLDMEM" ]]; then
  if [[ $DRY -eq 0 ]]; then
    cp -p "$CFG_DIR/env" "$CFG_DIR/env.bak-$STAMP"
    sed 's/^MEM_DIR=/# первая версия, больше не читается: MEM_DIR=/' "$CFG_DIR/env.bak-$STAMP" >"$CFG_DIR/env"   # не sed -i: он по-разному понимает -i в разных сборках
    if [[ -f "$OLDMEM/MEMORY.md" ]] && ! grep -qxF -- "$OLDMEM" "$CFG_DIR/projects" 2>/dev/null; then
      add_line "$OLDMEM" "$CFG_DIR/projects"
    fi
  fi
  mark "$CFG_DIR/env (MEM_DIR первой версии -> список проектов)"
fi
if ! grep -qxF -- "$MEM" "$CFG_DIR/projects" 2>/dev/null; then
  [[ $DRY -eq 0 ]] && { mkdir -p "$CFG_DIR"; add_line "$MEM" "$CFG_DIR/projects"; }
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
if [[ -z "$OWNER" ]]; then
  [[ $DRY -eq 0 ]] && printf '%s\n' "$MEMROOT" >"$MEM/.project-path"
  mark "$MEM/.project-path (хозяин памяти)"
fi
# где лежат настройки проекта (хук, правила, CLAUDE.md) - чтобы memory-sync взял их в копию
if [[ "$SCOPE" != "$CL" && "$(cat "$MEM/.project-scope" 2>/dev/null || true)" != "$SCOPE" ]]; then
  [[ $DRY -eq 0 ]] && printf '%s\n' "$SCOPE" >"$MEM/.project-scope"
  mark "$MEM/.project-scope (настройки проекта для memory-sync)"
fi

# 4. хук и правила
put "$HERE/hooks/guard-bash.py" "$SCOPE/hooks/guard-bash.py" 755
[[ -f "$SCOPE/hooks/precompact-hint.sh" ]] || put "$HERE/hooks/precompact-hint.sh" "$SCOPE/hooks/precompact-hint.sh" 755   # свой текст не затирать
if [[ ! -f "$SCOPE/hooks/guard-rules.json" ]]; then
  run cp "$HERE/hooks/guard-rules.json" "$SCOPE/hooks/"
  mark "$SCOPE/hooks/guard-rules.json (примеры - замените своими)"
fi
if [[ ! -f "$SCOPE/hooks/rules-check.json" ]]; then    # правила rules-check: свои не затирать
  run cp "$HERE/hooks/rules-check.json" "$SCOPE/hooks/"
  mark "$SCOPE/hooks/rules-check.json (остановка /compact без записи в память; текстовые правила - примеры, выключены)"
fi
# прошлые версии писали журнал рядом с хуком (в проекте - в его дереве, с текстом команд)
if [[ -f "$SCOPE/hooks/guard-bash.log" ]]; then
  say "ВНИМАНИЕ: старый журнал $SCOPE/hooks/guard-bash.log - в нём текст команд; новый журнал -"
  say "  ~/.cache/agent-memory-kit/guard-bash.log. Старый перенесите или удалите, в git проекта не кладите."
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
# hooks_edit ФАЙЛ ДЕЙСТВИЕ: add - поставить хуки набора; drop - убрать их (для ~/.claude/settings.json
# после первой версии). Печатает, что изменено; файл меняется только при изменениях, копия рядом.
hooks_edit() {
  python3 - "$1" "$2" "$SCOPE/hooks/guard-bash.py" "$BIN/memory-find-hook" "$CL/hooks/guard-bash.py" "$DRY" "$STAMP" "$SCOPE/hooks/precompact-hint.sh" "$CL/hooks/precompact-hint.sh" "$BIN/rules-check" <<'PY'
import json, os, shlex, shutil, sys
path, action, guard, finder, gguard, dry, stamp, pre, gpre, rules = sys.argv[1:11]
s = json.load(open(path)) if os.path.exists(path) and os.path.getsize(path) else {}
hooks = s.setdefault("hooks", {})
changed = []


def norm(cmd):
    """Команда хука без различий в записи: ~ и кавычки (запись из examples и наша - одна)."""
    try:
        return [os.path.expanduser(w) for w in shlex.split(cmd)]
    except ValueError:
        return [cmd]


if action == "drop":
    ours = [norm("python3 " + shlex.quote(gguard)), norm(shlex.quote(finder)), ["python3", gguard], norm(shlex.quote(gpre)),
            norm(shlex.quote(rules))]
    for event in ("PreToolUse", "UserPromptSubmit", "PreCompact", "Stop"):
        lst = hooks.get(event, [])
        n = sum(len(e.get("hooks", [])) for e in lst)
        for e in lst:
            e["hooks"] = [h for h in e.get("hooks", []) if norm(h.get("command", "")) not in ours]
        lst[:] = [e for e in lst if e.get("hooks")]
        if sum(len(e.get("hooks", [])) for e in lst) != n:
            changed.append("-" + event)
else:
    # Команду хука Claude Code запускает через оболочку: путь с пробелом - в кавычках
    # (иначе guard-bash падает с кодом 2 и блокирует все команды Bash).
    # onFailure: block - если хук не запустился, упал или не уложился в timeout,
    # команда блокируется (по умолчанию Claude Code такую ошибку пропускает).
    want = [
        ("PreToolUse", "Bash", "python3 " + shlex.quote(guard), "python3 " + guard, "block"),
        ("UserPromptSubmit", None, shlex.quote(finder), finder, None),
        # PreCompact: вывод хука - указания для сводки при сжатии разговора
        ("PreCompact", None, shlex.quote(pre), pre, None),
        # rules-check: остановка ручного /compact без записи в память и свои текстовые правила.
        # Без onFailure: сбой этого хука работу не блокирует (это порядок, а не сторож).
        ("PreCompact", None, shlex.quote(rules), rules, None),
        ("PreToolUse", "Write|Edit|Bash", shlex.quote(rules), rules, None),
        ("Stop", None, shlex.quote(rules), rules, None),
    ]
    for event, matcher, cmd, old, onfail in want:
        label = event if cmd != shlex.quote(rules) else event + "(rules-check)"
        lst = hooks.setdefault(event, [])
        if old != cmd:   # запись прошлой версии без кавычек не работала - убрать
            for e in lst:
                e["hooks"] = [h for h in e.get("hooks", []) if h.get("command") != old]
            lst[:] = [e for e in lst if e.get("hooks")]
        mine = [h for e in lst for h in e.get("hooks", []) if norm(h.get("command", "")) == norm(cmd)]
        if not mine:
            h = {"type": "command", "command": cmd, "timeout": 10}
            entry = {"hooks": [h]}
            if matcher:
                entry = {"matcher": matcher, **entry}
            lst.append(entry)
            mine = [h]
            changed.append(label)
        for h in mine:
            if onfail and h.get("onFailure") != onfail:
                h["onFailure"] = onfail
                if label not in changed:
                    changed.append(label + " onFailure")
if changed and dry != "1":
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if os.path.exists(path):
        shutil.copy2(path, path + ".bak-" + stamp)
    json.dump(s, open(path, "w"), ensure_ascii=False, indent=2)
print(" ".join(changed))
PY
}
if [[ $SETTINGS -eq 1 ]]; then
  add=$(hooks_edit "$SETTINGS_FILE" add)
  [[ -n "$add" ]] && mark "$SETTINGS_FILE (хуки: $add)"
else
  say "settings не трогаю; пример хуков - examples/settings-hooks.json"
fi
if [[ "$SCOPE" != "$CL" && -f "$CL/settings.json" ]]; then
  if [[ $RMGLOBAL -eq 1 ]]; then
    dropped=$(hooks_edit "$CL/settings.json" drop)
    [[ -n "$dropped" ]] && mark "$CL/settings.json (убраны хуки набора: $dropped)"
  elif grep -qE 'guard-bash\.py|memory-find-hook|precompact-hint|rules-check' "$CL/settings.json"; then
    say "ВНИМАНИЕ: в $CL/settings.json есть хуки набора - они действуют на все проекты"
    say "  (их ставила первая версия). Убрать: ./install.sh --project $PROJECT --remove-global-hooks"
  fi
elif [[ $RMGLOBAL -eq 1 ]]; then
  say "--remove-global-hooks - только вместе с --project"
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
MEM_DIR="$MEM" python3 "$HERE/bin/memory-lint" || true   # своя версия, не стоящая в ~/.local/bin
# версия Claude Code и правило имён каталогов - для поставленного проекта, а не для каталога запуска
(cd "$MEMROOT" && python3 "$HERE/bin/memory-lint" --compat) || true
echo
echo "Готово. Дальше: откройте $MEM/MEMORY.md, впишите свои правила и области; память"
echo "наполняется по ходу работы. Проверка после правок - memory-lint."
