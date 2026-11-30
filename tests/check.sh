#!/bin/bash
# Проверка agent-memory-kit в чистых HOME: изоляция проектов, установщик, memory-sync,
# guard-bash, skills-rotate. Запуск: tests/check.sh "$PWD" "$(mktemp -d)"
KIT="$(cd "$1" && pwd)"; mkdir -p "$2"; W="$(cd "$2" && pwd)"
[[ "$W" == *" "* ]] && { echo "рабочий каталог - без пробелов (пробелы в пути проверяет раздел 7)" >&2; exit 2; }
pass=0; fail=0
ok()  { echo "  OK   $*"; pass=$((pass+1)); }
bad() { echo "  FAIL $*"; fail=$((fail+1)); }
chk() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
env_for() { echo "env -i HOME=$1 PATH=$1/.local/bin:/usr/bin:/bin LANG=C.UTF-8"; }

echo "== 1. память одного проекта не попадает в другой"
H=$W/h1; mkdir -p $H/a $H/b; E=$(env_for $H)
(cd $KIT && $E ./install.sh --project $H/a >/dev/null && $E ./install.sh --project $H/b >/dev/null)
MA=$H/.claude/projects/$(echo $H/a | sed 's/[^A-Za-z0-9]/-/g')/memory
printf -- '---\nname: zebra-note\ndescription: zebrafish only in A\n---\nzebrafish\n' > $MA/zebra-note.md
oa=$(cd $H/a && echo '{"prompt":"zebrafish crash","session_id":"a'$$$RANDOM'","cwd":"'$H/a'"}' | $E memory-find-hook)
ob=$(cd $H/b && echo '{"prompt":"zebrafish crash","session_id":"b'$$$RANDOM'","cwd":"'$H/b'"}' | $E memory-find-hook)
chk "хук в A находит заметку A" '[[ "$oa" == *zebra-note* ]]'
chk "хук в B не видит заметку A" '[[ "$ob" != *zebra-note* ]]'
fb=$(cd $H/b && $E memory-find zebrafish 2>&1)
chk "memory-find в B не видит заметку A" '[[ "$fb" != *zebra-note* ]]'
fn=$(cd $H && mkdir -p $H/c && cd $H/c && $E memory-find zebrafish 2>&1)
chk "вне проекта с памятью - отказ, а не чужая память" '[[ "$fn" == *"нет памяти"* ]]'

echo "== 2. --project и --no-settings не трогают общее и чужое"
H=$W/h2; mkdir -p $H/p $H/.local/bin $H/.claude/hooks; E=$(env_for $H)
echo "# my own" > $H/.local/bin/memory-lint; chmod +x $H/.local/bin/memory-lint
echo "# my hook" > $H/.claude/hooks/guard-bash.py
echo "# my claude" > $H/.claude/CLAUDE.md
(cd $KIT && $E ./install.sh --project $H/p --no-settings > $W/inst2.txt 2>&1)
chk "своя утилита не перезаписана" 'grep -qx "# my own" $H/.local/bin/memory-lint'
chk "свой хук в ~/.claude не перезаписан" 'grep -qx "# my hook" $H/.claude/hooks/guard-bash.py'
chk "~/.claude/CLAUDE.md не тронут" '[[ "$(cat $H/.claude/CLAUDE.md)" == "# my claude" ]]'
chk "блок CLAUDE.md - в проекте" 'grep -q agent-memory-kit $H/p/.claude/CLAUDE.md'
chk "settings не созданы (--no-settings)" '[[ ! -e $H/.claude/settings.json && ! -e $H/p/.claude/settings.local.json ]]'
chk "предупреждение о пропуске" 'grep -q "ПРОПУСК: $H/.local/bin/memory-lint" $W/inst2.txt'
(cd $KIT && $E ./install.sh --project $H/p >/dev/null 2>&1)
chk "--project: хуки в settings.local.json проекта" 'grep -q guard-bash $H/p/.claude/settings.local.json'
chk "--project: ~/.claude/settings.json не создан" '[[ ! -e $H/.claude/settings.json ]]'
(cd $KIT && $E ./install.sh --project $H/p --force >/dev/null 2>&1)
chk "--force: замена с копией .bak" 'grep -q agent-memory-kit $H/.local/bin/memory-lint 2>/dev/null || ! grep -qx "# my own" $H/.local/bin/memory-lint; ls $H/.local/bin/memory-lint.bak-* >/dev/null 2>&1'

echo "== 3. --dry-run и повтор"
H=$W/h3; mkdir -p $H; E=$(env_for $H)
(cd $KIT && $E ./install.sh --dry-run >/dev/null 2>&1)
chk "--dry-run ничего не создал" '[[ -z "$(ls -A $H)" ]]'
(cd $KIT && $E ./install.sh >/dev/null 2>&1); r=$(cd $KIT && $E ./install.sh 2>&1)
chk "повторная установка - изменений нет" '[[ "$r" == *"Изменений нет"* ]]'

echo "== 4. memory-sync собирает только своё"
H=$W/h3; E=$(env_for $H)
python3 - $H/.claude/settings.json <<'PY'
import json,sys; p=sys.argv[1]; s=json.load(open(p)); s["env"]={"MY_API":"zzzz-not-hooks"}; json.dump(s,open(p,"w"))
PY
mkdir -p $W/lib/shared-skill; printf -- '---\nname: shared-skill\ndescription: x\n---\n' > $W/lib/shared-skill/SKILL.md
ln -s $W/lib/shared-skill $H/.claude/skills/shared-skill
M=$H/.claude/projects/$(echo $H | sed 's/[^A-Za-z0-9]/-/g')/memory
printf -- '---\nname: db-note\ndescription: db\n---\nбаза на db1\n' > $M/db-note.md
$E memory-sync --no-push; B=$H/agent-brain
echo stray > $B/stray.txt; $E memory-sync --no-push
chk "settings: только hooks" '[[ ! -e $B/setup/settings.json ]] && ! grep -rq zzzz-not-hooks $B --exclude-dir=.git && grep -q guard-bash $B/setup/settings.hooks.json'
chk "навык-ссылка осталась ссылкой" '[[ "$(git -C $B ls-files -s skills/on/shared-skill | cut -c1-6)" == 120000 ]]'
chk "посторонний файл не закоммичен" '[[ -z "$(git -C $B ls-files stray.txt)" ]]'
chk "память лежит по проекту" '[[ -n "$(git -C $B ls-files "memory/*/db-note.md")" ]]'
printf -- '---\nname: db-note\ndescription: db\n---\nбаза на db1, password: Hunter2xyz99\n' > $M/db-note.md
printf -- '---\nname: path-note\ndescription: p\n---\ntoken: ~/.secrets/x, password=/root/secret/db\n' > $M/path-note.md
$E memory-sync --no-push
chk "пароль в заметке вырезан" '! git -C $B show HEAD:$(git -C $B ls-files "memory/*/MEMORY.md" | sed "s/MEMORY.md/db-note.md/") >/dev/null 2>&1'
chk "пометка «был в истории»" 'grep -q "db-note.md - был в истории" $B/SECRETS-REMOVED.md'
chk "путь к секрету не считается секретом" '[[ -n "$(git -C $B ls-files "memory/*/path-note.md")" ]]'
chk "свои файлы набора не ложно-секретны" '! grep -q "setup/\|skills/" $B/SECRETS-REMOVED.md'
git init -q --bare $W/remote.git; tmp=$W/other; git init -q -b main $tmp; echo x > $tmp/x
git -C $tmp -c user.name=t -c user.email=t@t add x; git -C $tmp -c user.name=t -c user.email=t@t commit -qm other
git -C $tmp push -q $W/remote.git main; before=$(git -C $W/remote.git rev-parse main)
echo "BRAIN_REMOTES=\"$W/remote.git\"" >> $H/.config/agent-memory-kit/env
$E memory-sync
chk "чужая история на приёмнике не затёрта" '[[ "$(git -C $W/remote.git rev-parse main)" == "$before" ]]'
chk "ошибка раздачи в журнале" 'grep -q "ОШИБКА раздачи" $H/.cache/agent-memory-kit/memory-sync.log'

echo "== 5. guard-bash"
G=$H/.claude/hooks/guard-bash.py; R=$H/.claude/hooks/guard-rules.json
inp() { python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]}}))' "$1"; }
inp "ls -la" | python3 $G 2>/dev/null; chk "обычная команда проходит" '[[ $? -eq 0 ]]'
inp "rm -rf /" | python3 $G 2>/dev/null; chk "rm -rf / блок" '[[ $? -eq 2 ]]'
inp "rm -rf / # owner-ok: тест" | python3 $G 2>/dev/null; chk "owner-ok пропускает (по умолчанию)" '[[ $? -eq 0 ]]'
cp $R $R.orig; python3 -c 'import json,sys; p=sys.argv[1]; s=json.load(open(p)); s["allow_owner_ok"]=False; json.dump(s,open(p,"w"))' $R
inp "rm -rf / # owner-ok: тест" | python3 $G 2>/dev/null; chk "allow_owner_ok:false - owner-ok не помогает" '[[ $? -eq 2 ]]'
echo "{broken" > $R; inp "ls" | python3 $G 2>/dev/null; chk "битые правила - блок, а не пропуск" '[[ $? -eq 2 ]]'
echo "not json" | python3 $G 2>/dev/null; chk "битый вход - блок" '[[ $? -eq 2 ]]'
cp $R.orig $R

echo "== 6. skills-rotate: запись с пробелами засчитана"
mkdir -p $H/.claude/skills/spaced; printf -- '---\nname: spaced\ndescription: x\n---\n' > $H/.claude/skills/spaced/SKILL.md
mkdir -p $H/.claude/projects/x; D=$(date +%F)
echo "{\"type\": \"assistant\", \"timestamp\": \"${D}T10:00:00Z\", \"message\": {\"content\": [{\"type\": \"tool_use\", \"name\": \"Skill\", \"input\": {\"skill\": \"spaced\"}}]}}" > $H/.claude/projects/x/s.jsonl
o=$($E skills-rotate); chk "spaced засчитан" '[[ "$o" == *"spaced $D"* ]]'
mkdir -p $H/.claude/skills/viabash; printf -- '---\nname: viabash\ndescription: x\n---\n' > $H/.claude/skills/viabash/SKILL.md
echo "{\"type\":\"assistant\",\"timestamp\":\"${D}T11:00:00Z\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"Bash\",\"input\":{\"command\":\"sed -n 1,80p ~/.claude/skills/viabash/SKILL.md; cat /x/skills/ghost/SKILL.md\"}}]}}" >> $H/.claude/projects/x/s.jsonl
o=$($E skills-rotate); chk "чтение навыка через Bash засчитано" '[[ "$o" == *"viabash $D"* ]]'
chk "несуществующий навык из текста команды не считается" '[[ "$o" != *ghost* ]]'

echo "== 7. домашний каталог с пробелом, обновление со старой версии"
HS="$W/h7/Имя Фамилия"; mkdir -p "$HS"
ES=(env -i "HOME=$HS" "PATH=$HS/.local/bin:/usr/bin:/bin" LANG=C.UTF-8)
# запись хука, как её оставляла первая версия (без кавычек)
mkdir -p "$HS/.claude"
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"python3 %s/.claude/hooks/guard-bash.py"}]}]}}' "$HS" > "$HS/.claude/settings.json"
(cd "$KIT" && "${ES[@]}" ./install.sh >/dev/null 2>&1)
res=$(python3 - "$HS" <<'PY'
import json, os, subprocess, sys
H = sys.argv[1]
s = json.load(open(H + "/.claude/settings.json"))
pre = [h["command"] for e in s["hooks"]["PreToolUse"] for h in e["hooks"]]
out = ["pre=%d" % len(pre)]
for ev, want in (("PreToolUse", 2), ("UserPromptSubmit", 0)):
    for e in s["hooks"][ev]:
        for h in e["hooks"]:
            inp = json.dumps({"tool_name": "Bash", "tool_input": {"command": "rm -rf /"}, "prompt": "x", "session_id": "h7%d" % os.getpid()})
            r = subprocess.run(["sh", "-c", h["command"]], input=inp, capture_output=True, text=True,
                               env={"HOME": H, "PATH": H + "/.local/bin:/usr/bin:/bin"})
            out.append("%s=%s" % (ev, "ok" if r.returncode == want and "guard-bash:" in r.stderr + ("guard-bash:" if want == 0 else "") else "bad%d" % r.returncode))
print(" ".join(out))
PY
)
chk "старая запись без кавычек заменена, дублей нет" '[[ "$res" == pre=1* ]]'
chk "guard-bash запускается из пути с пробелом и блокирует" '[[ "$res" == *"PreToolUse=ok"* ]]'
chk "хук подсказок запускается из пути с пробелом" '[[ "$res" == *"UserPromptSubmit=ok"* ]]'
"${ES[@]}" memory-sync --no-push
chk "memory-sync в пути с пробелом собрал память" '[[ -n "$(git -C "$HS/agent-brain" ls-files "memory/*/MEMORY.md")" ]]'

echo; echo "ИТОГ: прошло $pass, не прошло $fail"
