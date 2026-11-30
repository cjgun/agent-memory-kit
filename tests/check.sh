#!/bin/bash
# Проверка agent-memory-kit в чистых HOME: изоляция проектов, установщик, memory-sync,
# guard-bash, skills-rotate, обновление с первой версии. Запуск: tests/check.sh "$PWD" "$(mktemp -d)"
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

echo "== 8. второй разбор: пустые каталоги, граница бэкапа, слаги, типы, поиск"
H=$W/h8; mkdir -p $H/p; E=$(env_for $H)
(cd $KIT && $E ./install.sh --project $H/p >/dev/null 2>&1)
M8=$H/.claude/projects/$(echo $H/p | sed 's/[^A-Za-z0-9]/-/g')/memory; B=$H/agent-brain
$E memory-sync --no-push; rc=$?
chk "нет ~/.claude/skills: memory-sync код 0 и первый коммит есть" '[[ $rc -eq 0 && -n "$(git -C $B ls-files "memory/*/MEMORY.md")" ]]'
printf -- '---\nname: pw\ndescription: p\n---\npassword: Hunter2xyz99\n' > $M8/pw-note.md
head0=$(git -C $B rev-parse HEAD)
$E SECRET_RX_EXTRA='(' memory-sync --no-push 2>/dev/null; rc=$?
chk "сбой проверки секретов: код не 0, коммита нет" '[[ $rc -ne 0 && "$(git -C $B rev-parse HEAD)" == "$head0" ]]'
chk "сбой проверки секретов: пароль не в git" '[[ -z "$(git -C $B ls-files "memory/*/pw-note.md")" ]]'
echo staged > $B/stray-staged.txt; git -C $B add stray-staged.txt
echo "password: Hunter2xyz99" > $B/private.txt
$E memory-sync --no-push
chk "посторонний файл из индекса не закоммичен" '[[ -z "$(git -C $B ls-tree -r --name-only HEAD stray-staged.txt)" ]]'
chk "посторонний файл с паролем не удалён с диска" '[[ -f $B/private.txt ]]'
chk "пароль из памяти вырезан и при посторонних файлах" '[[ -z "$(git -C $B ls-tree -r --name-only HEAD | grep pw-note)" ]]'

mkdir -p $H/alpha-x $H/alpha_x
(cd $KIT && $E ./install.sh --project $H/alpha-x >/dev/null 2>&1)
(cd $KIT && $E ./install.sh --project $H/alpha_x > $W/inst8.txt 2>&1); rc=$?
chk "второй проект с тем же слагом: установщик отказал" '[[ $rc -ne 0 ]] && grep -q "ОТКАЗ" $W/inst8.txt'
MX=$H/.claude/projects/$(echo $H/alpha-x | sed 's/[^A-Za-z0-9]/-/g')/memory
printf -- '---\nname: okapi\ndescription: okapi only in alpha-x\n---\nokapi\n' > $MX/okapi-note.md
f1=$(cd $H/alpha-x && $E memory-find okapi 2>&1); f2=$(cd $H/alpha_x && $E memory-find okapi 2>&1)
h2=$(echo '{"prompt":"okapi crash","session_id":"s8'$$$RANDOM'","cwd":"'$H/alpha_x'"}' | $E memory-find-hook)
chk "memory-find в своём проекте находит" '[[ "$f1" == *okapi-note* ]]'
chk "memory-find в проекте с тем же слагом - отказ" '[[ "$f2" != *okapi-note* && "$f2" == *"занята"* ]]'
chk "хук в проекте с тем же слагом молчит" '[[ "$h2" != *okapi-note* ]]'

G=$H/p/.claude/hooks/guard-bash.py; R=$H/p/.claude/hooks/guard-rules.json; cp $R $R.orig
setr() { python3 -c 'import json,sys; p=sys.argv[1]; s=json.load(open(p)); exec(sys.argv[2]); json.dump(s,open(p,"w"))' $R "$1"; }
setr 's["allow_owner_ok"]="false"'; inp "rm -rf / # owner-ok: x" | python3 $G 2>/dev/null
chk "allow_owner_ok строкой - блок" '[[ $? -eq 2 ]]'; cp $R.orig $R
setr 's["rules"][0]["all"]=s["rules"][0]["all"][0]'; inp "rm -rf /" | python3 $G 2>/dev/null
chk "all строкой вместо списка - блок" '[[ $? -eq 2 ]]'; cp $R.orig $R
setr 's["rules"]={"a":1}'; inp "ls" | python3 $G 2>/dev/null
chk "rules объектом вместо списка - блок" '[[ $? -eq 2 ]]'; cp $R.orig $R
echo '{"tool_name":"Bash","tool_input":"rm -rf /"}' | python3 $G 2>/dev/null
chk "tool_input строкой - блок (код 2, не 1)" '[[ $? -eq 2 ]]'
echo '{"tool_name":"Bash","tool_input":{"command":["rm","-rf","/"]}}' | python3 $G 2>/dev/null
chk "command списком - блок" '[[ $? -eq 2 ]]'
inp "ls -la" | python3 $G 2>/dev/null; chk "после всего обычная команда проходит" '[[ $? -eq 0 ]]'
chk "в settings у guard-bash onFailure: block" 'python3 -c "import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if any(h.get(\"onFailure\")==\"block\" for e in s[\"hooks\"][\"PreToolUse\"] for h in e[\"hooks\"]) else 1)" $H/p/.claude/settings.local.json'

H=$W/h9; mkdir -p $H/.local/bin $H/q; E=$(env_for $H)
printf '#!/bin/sh\ntouch %s/own-lint-ran\n' $H > $H/.local/bin/memory-lint; chmod +x $H/.local/bin/memory-lint
(cd $KIT && $E ./install.sh --project $H/q >/dev/null 2>&1)
chk "установщик не запускает чужой memory-lint, который пропустил" '[[ ! -e $H/own-lint-ran ]]'

MQ=$H/.claude/projects/$(echo $H/q | sed 's/[^A-Za-z0-9]/-/g')/memory
printf -- '- [ ] gnu-tapir сверить настройку\n' >> $MQ/open-example.md
o=$(cd $H/q && $E memory-find tapir 2>&1); rc=$?
chk "совпадение только в открытом - находка, код 0" '[[ $rc -eq 0 && "$o" == *open-example* ]]'
o=$(cd $H/q && $E memory-find zzqqxx-net 2>&1); rc=$?
chk "нет совпадений - код 1" '[[ $rc -eq 1 ]]'

mkdir -p $H/.claude/skills/globbed $H/.claude/skills/echoed $H/.claude/projects/y
for s in globbed echoed; do printf -- '---\nname: %s\ndescription: x\n---\n' $s > $H/.claude/skills/$s/SKILL.md; done
python3 - $H/.claude/projects/y/s.jsonl $H "$(date -d '-20 days' +%F)" <<'PY'
import json, sys, datetime
f, H, old = sys.argv[1:4]
st = H + "/.claude/skills-off/skills-rotate.json"
import os; os.makedirs(os.path.dirname(st), exist_ok=True)
json.dump({"seen": {"globbed": old, "echoed": old}}, open(st, "w"))
d = datetime.date.today().isoformat() + "T10:00:00Z"
rows = [{"name": "Glob", "input": {"pattern": "*.md", "path": H + "/.claude/skills/globbed"}},
        {"name": "Bash", "input": {"command": "echo " + H + "/.claude/skills/echoed/"}}]
with open(f, "w") as o:
    for r in rows:
        o.write(json.dumps({"type": "assistant", "timestamp": d, "message": {"content": [dict(type="tool_use", **r)]}}) + "\n")
PY
o=$($E skills-rotate)
chk "Glob по каталогу навыка засчитан" '[[ "$o" == *"globbed $(date +%F)"* ]]'
chk "путь навыка в echo не засчитан, навык уходит" '[[ "$o" != *"echoed $(date +%F)"* && "$o" == *"убрать (1): echoed"* ]]'

echo "== 9. обновление с первой версии 24d2cbd"
H=$W/h10; mkdir -p $H/proj $W/v1; E=$(env_for $H)
git -C $KIT archive 24d2cbd | tar -x -C $W/v1
(cd $W/v1 && $E ./install.sh >/dev/null 2>&1)
MH=$H/.claude/projects/$(echo $H | sed 's/[^A-Za-z0-9]/-/g')/memory
printf -- '---\nname: gone\ndescription: g\n---\nстарое\n' > $MH/gone-note.md
$E memory-sync --no-push >/dev/null 2>&1
chk "первая версия положила заметку в копию (плоско)" '[[ -n "$(git -C $H/agent-brain ls-files memory/gone-note.md)" ]]'
(cd $KIT && $E ./install.sh --project $H/proj --force > $W/inst10.txt 2>&1)
chk "--project: предупреждение о глобальных хуках первой версии" 'grep -q "remove-global-hooks" $W/inst10.txt'
(cd $KIT && $E ./install.sh --project $H/proj --remove-global-hooks >/dev/null 2>&1)
chk "--remove-global-hooks убрал хуки набора из ~/.claude/settings.json" '! grep -qE "guard-bash|memory-find-hook" $H/.claude/settings.json'
chk "MEM_DIR первой версии - в списке проектов, строка env закомментирована" 'grep -qxF "$MH" $H/.config/agent-memory-kit/projects && ! grep -q "^MEM_DIR=" $H/.config/agent-memory-kit/env'
mv $MH/gone-note.md $W/gone-note.md.moved
$E memory-sync --no-push
chk "снятая заметка ушла из текущего коммита (и плоская копия первой версии)" '[[ -z "$(git -C $H/agent-brain ls-tree -r --name-only HEAD | grep gone-note)" ]]'
chk "память обоих проектов в копии по слагам" '[[ "$(git -C $H/agent-brain ls-files "memory/*/MEMORY.md" | wc -l)" -eq 2 ]]'

echo; echo "ИТОГ: прошло $pass, не прошло $fail"
