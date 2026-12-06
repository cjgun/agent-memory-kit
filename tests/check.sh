#!/bin/bash
# Проверка agent-memory-kit в чистых HOME: изоляция проектов, установщик, memory-sync,
# guard-bash, skills-rotate, обновление с первой версии. Запуск: tests/check.sh "$PWD" "$(mktemp -d)"
KIT="$(cd "$1" && pwd)"; mkdir -p "$2"; W="$(cd "$2" && pwd)"
[[ "$W" == *" "* ]] && { echo "рабочий каталог - без пробелов (пробелы в пути проверяет раздел 7)" >&2; exit 2; }
export GUARD_LOG="$W/guard-test.log"   # иначе хук писал бы в настоящий ~/.cache запускающего

# без этих программ проверки ничего не значат - останавливаемся сразу, а не считаем провалы
miss=()
for c in rsync python3 git; do command -v "$c" >/dev/null 2>&1 || miss+=("$c"); done
if [[ ${#miss[@]} -gt 0 ]]; then
  echo "check.sh: нет ${miss[*]} - проверки не запускались (Ubuntu: sudo apt-get install ${miss[*]})" >&2
  exit 2
fi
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
chk "--force: замена с копией .bak" '! grep -qx "# my own" $H/.local/bin/memory-lint && grep -qx "# my own" $H/.local/bin/memory-lint.bak-*'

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
printf -- '---\nname: ru-note\ndescription: r\n---\nпароль от базы: Hunter2SuperSecret\n' > $M/ru-note.md
printf -- '---\nname: ru2-note\ndescription: r\n---\nтокен бота = 12345abcdeFGH\n' > $M/ru2-note.md
printf -- '---\nname: ru-ok-note\ndescription: r\n---\nпароль от базы: ~/.secrets/db, ключ хоста SHA256:05RZwa1RNFMuabcdef12, ключевой параметр: значение\n' > $M/ru-ok-note.md
$E memory-sync --no-push
chk "пароль в заметке вырезан" 'git -C $B rev-parse -q --verify HEAD >/dev/null && ! git -C $B show HEAD:$(git -C $B ls-files "memory/*/MEMORY.md" | sed "s/MEMORY.md/db-note.md/") >/dev/null 2>&1'
chk "пометка «был в истории»" 'grep -q "db-note.md - был в истории" $B/SECRETS-REMOVED.md'
chk "русское «пароль от базы:» вырезано" '[[ -z "$(git -C $B ls-files "memory/*/ru-note.md")" ]] && grep -q "ru-note.md" $B/SECRETS-REMOVED.md'
chk "русское «токен бота =» вырезано" '[[ -z "$(git -C $B ls-files "memory/*/ru2-note.md")" ]]'
chk "русский путь к секрету и отпечаток ключа - не секрет" '[[ -n "$(git -C $B ls-files "memory/*/ru-ok-note.md")" ]]'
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
pre = [h["command"] for e in s["hooks"]["PreToolUse"] for h in e["hooks"] if "guard-bash" in h["command"]]
out = ["pre=%d" % len(pre)]
for ev, want in (("PreToolUse", 2), ("UserPromptSubmit", 0)):
    for e in s["hooks"][ev]:
        for h in e["hooks"]:
            if "rules-check" in h["command"]:      # у него свой раздел проверок
                continue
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
chk "посторонний файл из индекса не закоммичен" 'git -C $B rev-parse -q --verify HEAD >/dev/null && [[ -z "$(git -C $B ls-tree -r --name-only HEAD stray-staged.txt)" ]]'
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
# Раздел ставит первую версию набора, а её memory-sync звал «rsync --mkpath». На Ubuntu (GNU rsync)
# это есть, на openrsync и старом rsync 3.2.3 - нет: там раздел упадёт на одной проверке, и это
# ограничение rsync, а не набора. Нужен GNU rsync.
H=$W/h10; mkdir -p $H/proj $W/v1; E=$(env_for $H)
git -C $KIT cat-file -e "24d2cbd^{commit}" 2>/dev/null || bad "нет истории git (24d2cbd) - раздел 9 не проверяет, запускайте из клона"
git -C $KIT archive 24d2cbd | tar -x -C $W/v1
(cd $W/v1 && $E ./install.sh >/dev/null 2>&1)
MH=$H/.claude/projects/$(echo $H | sed 's/[^A-Za-z0-9]/-/g')/memory
printf -- '---\nname: gone\ndescription: g\n---\nстарое\n' > $MH/gone-note.md
$E memory-sync --no-push >/dev/null 2>&1
chk "первая версия положила заметку в копию (плоско)" '[[ -n "$(git -C $H/agent-brain ls-files memory/gone-note.md)" ]]'
(cd $KIT && $E ./install.sh --project $H/proj --force > $W/inst10.txt 2>&1)
chk "--project: предупреждение о глобальных хуках первой версии" 'grep -q "remove-global-hooks" $W/inst10.txt'
(cd $KIT && $E ./install.sh --project $H/proj --remove-global-hooks >/dev/null 2>&1)
chk "--remove-global-hooks убрал хуки набора из ~/.claude/settings.json" '[[ -f $H/.claude/settings.json ]] && ! grep -qE "guard-bash|memory-find-hook" $H/.claude/settings.json'
chk "MEM_DIR первой версии - в списке проектов, строка env закомментирована" 'grep -qxF "$MH" $H/.config/agent-memory-kit/projects && ! grep -q "^MEM_DIR=" $H/.config/agent-memory-kit/env'
mv $MH/gone-note.md $W/gone-note.md.moved
$E memory-sync --no-push
chk "снятая заметка ушла из текущего коммита (и плоская копия первой версии)" '[[ -z "$(git -C $H/agent-brain ls-tree -r --name-only HEAD | grep gone-note)" ]]'
chk "память обоих проектов в копии по слагам" '[[ "$(git -C $H/agent-brain ls-files "memory/*/MEMORY.md" | wc -l)" -eq 2 ]]'

echo "== 10. восстановление из копии по README"
H=$W/h11; mkdir -p $H; E=$(env_for $H)
(cd $KIT && $E ./install.sh >/dev/null 2>&1)
MO=$H/.claude/projects/$(echo $H | sed 's/[^A-Za-z0-9]/-/g')/memory
printf -- '---\nname: keep\ndescription: k\n---\nважное, пробел в имени файла\n' > "$MO/keep note.md"
# своя память: примеры шаблона убраны, область переименована (README, «После установки», шаг 3)
rm $MO/area-example.md $MO/open-example.md $MO/example-note.md
printf '# Память\n\n## Области знаний\n\n- [Серверы](area-servers.md) - серверы\n' > $MO/MEMORY.md
printf -- '---\nname: area-servers\ndescription: индекс\n---\n- [Важное](keep note.md) - k\n' > $MO/area-servers.md
mkdir -p $H/.claude/skills/own-skill; printf -- '---\nname: own-skill\ndescription: x\n---\nтело\n' > $H/.claude/skills/own-skill/SKILL.md
$E memory-sync --no-push
N=$W/h12; mkdir -p $N; EN=$(env_for $N)
git clone -q $H/agent-brain $N/agent-brain
SO=$(echo $H | sed 's/[^A-Za-z0-9]/-/g'); SN=$(echo $N | sed 's/[^A-Za-z0-9]/-/g'); B=$N/agent-brain
mkdir -p $N/.claude/projects/$SN/memory
rsync -a $B/memory/$SO/ $N/.claude/projects/$SN/memory/
rsync -a $B/skills/on/ $N/.claude/skills/; [[ -d $B/skills/off ]] && rsync -a $B/skills/off/ $N/.claude/skills-off/
cp $B/setup/CLAUDE.md $N/.claude/CLAUDE.md; rsync -a $B/setup/hooks/ $N/.claude/hooks/
echo "$N" > $N/.claude/projects/$SN/memory/.project-path
(cd $KIT && $EN ./install.sh >/dev/null 2>&1)                 # установщик - после памяти
chk "примеры шаблона не примешались к восстановленной памяти" '[[ ! -e $N/.claude/projects/$SN/memory/area-example.md && ! -e $N/.claude/projects/$SN/memory/example-note.md ]]'
o=$(cd $N && $EN memory-lint 2>&1); chk "memory-lint на восстановленной памяти чист" '[[ "$o" == *"замечаний нет"* ]]'
chk "память восстановлена байт в байт (кроме .project-path)" 'diff -r -x .project-path $MO $N/.claude/projects/$SN/memory >/dev/null'
chk "навыки восстановлены" 'diff -r $H/.claude/skills $N/.claude/skills >/dev/null'
chk "правила guard-bash восстановлены" 'cmp -s $H/.claude/hooks/guard-rules.json $N/.claude/hooks/guard-rules.json'
o=$(cd $N && $EN memory-find важное 2>&1)
chk "поиск работает по восстановленной памяти" '[[ "$o" == *"keep note"* ]]'

echo "== 11. обходы guard-bash, таймер, без flock и timeout, кривые данные"
G=$H/.claude/hooks/guard-bash.py
for c in "rm -r -f /" "rm --recursive --force /" "rm -Rf \$HOME/" "sed -n '1e rm -rf /' x" "git push origin +main" "git push --force-with-lease origin main" \
         "cd / && rm -rf *" "cd ~; rm -rf .*" "rm -rf /home/user" "rm -rf /root" "rm -rf /etc" "git push -f origin HEAD:main"; do
  inp "$c" | python3 $G 2>/dev/null; chk "блок: $c" '[[ $? -eq 2 ]]'
done
for c in "rm -rf ./build" "git push origin main" "sed -n 1,5p f" "cat README.md" \
         "git push -f origin my-main-branch" "rm -rf /home/user/proj/dist" "cd /srv/app && rm -rf *" "cd / && ls"; do
  inp "$c" | python3 $G 2>/dev/null; chk "проходит: $c" '[[ $? -eq 0 ]]'
done
# под таймером PATH короткий: команды набора всё равно попадают в копию
env -i HOME=$H PATH=/usr/bin:/bin LANG=C.UTF-8 $H/.local/bin/memory-sync --no-push
chk "короткий PATH (systemd): команды набора в setup/bin" '[[ -n "$(git -C $H/agent-brain ls-files setup/bin/memory-lint)" ]]'
NB=$W/nobin; mkdir -p $NB
for c in bash git rsync python3 sed grep date find mkdir rmdir dirname basename cat wc sort tr head cp rm ls; do ln -sf "$(command -v $c)" $NB/$c; done
echo "x" >> "$MO/keep note.md"
env -i HOME=$H PATH=$NB LANG=C.UTF-8 $H/.local/bin/memory-sync --no-push; rc=$?
chk "без flock и timeout memory-sync работает" '[[ $rc -eq 0 && ! -e $H/agent-brain/.sync.lock.d ]] && git -C $H/agent-brain show HEAD --stat | grep -q "keep note"'
mkdir $H/agent-brain/.sync.lock.d
env -i HOME=$H PATH=$NB LANG=C.UTF-8 $H/.local/bin/memory-sync --no-push; rc=$?
chk "без flock: занятый замок - отказ" '[[ $rc -ne 0 ]]'
rmdir $H/agent-brain/.sync.lock.d
printf -- '\xef\xbb\xbf---\r\nname: crlf\r\ndescription: crlf note\r\n---\r\nbeaver\r\n' > $MO/crlf-note.md
printf 'нет frontmatter, beaver\n' > $MO/nofm.md
head -c 3000000 /dev/urandom > $H/.claude/skills/own-skill/blob.bin
o=$(cd $H && $E memory-find beaver 2>&1); rc=$?
chk "memory-find на CRLF/BOM и без frontmatter не падает" '[[ $rc -eq 0 && "$o" != *Traceback* ]]'
o=$(cd $H && $E memory-lint 2>&1)
chk "memory-lint на кривых заметках не падает" '[[ -n "$o" && "$o" != *Traceback* ]]'
echo "{broken" > $H/.claude/skills-off/skills-rotate.json 2>/dev/null || { mkdir -p $H/.claude/skills-off; echo "{broken" > $H/.claude/skills-off/skills-rotate.json; }
o=$($E skills-rotate 2>&1); rc=$?
chk "skills-rotate: битое состояние - понятная ошибка, не Traceback" '[[ $rc -ne 0 && "$o" == *"не читается"* && "$o" != *Traceback* ]]'
echo '{"seen":{}}' > $H/.claude/skills-off/skills-rotate.json
o=$($E skills-rotate --back no-such 2>&1); rc1=$?; o2=$($E skills-rotate --back ../../etc 2>&1); rc2=$?
chk "skills-rotate --back: нет навыка и ../ - отказ без Traceback" '[[ $rc1 -ne 0 && $rc2 -ne 0 && "$o$o2" != *Traceback* ]]'

echo "== 12. независимый разбор: имена файлов, список проектов, settings, слаги, кривые данные"
H=$W/h13; mkdir -p $H/p1 $H/p2 $H/p3; E=$(env_for $H); B=$H/agent-brain
(cd $KIT && $E ./install.sh >/dev/null 2>&1 && $E ./install.sh --project $H/p1 >/dev/null 2>&1 && $E ./install.sh --project $H/p2 >/dev/null 2>&1)
M=$H/.claude/projects/$(echo $H | sed 's/[^A-Za-z0-9]/-/g')/memory
printf 'AKIAABCDEFGHIJKLMNOT\n' > "$M/tr.txt "
printf -- '---\nname: x\ndescription: x\n---\nkey AKIAABCDEFGHIJKLMNOR\n' > "$M/new"$'\n'"line.md"
$E memory-sync --no-push; rc=$?
chk "ключ в файле с пробелом в конце и с переводом строки в имени не в git" '[[ $rc -eq 0 && -z "$(git -C $B grep -lE "AKIAABCDEFGHIJKLMNO[TR]" HEAD 2>/dev/null)" ]]'
P=$H/.config/agent-memory-kit/projects; printf '%s' "$(cat $P)" > $P
$E memory-sync --no-push; rc=$?
chk "projects без перевода строки в конце: последний проект на месте" '[[ $rc -eq 0 && "$(git -C $B ls-files "memory/*/MEMORY.md" | wc -l)" -eq 3 ]]'
(cd $KIT && $E ./install.sh --project $H/p3 >/dev/null 2>&1); $E memory-sync --no-push
chk "дописанный после этого проект - отдельной строкой" '[[ "$(wc -l < $P)" -eq 4 && "$(git -C $B ls-files "memory/*/MEMORY.md" | wc -l)" -eq 4 ]]'
cp $H/.claude/settings.json $W/settings.keep; echo '{"hooks": {' > $H/.claude/settings.json
$E memory-sync --no-push 2>/dev/null; rc=$?
chk "кривой settings.json - код 1" '[[ $rc -ne 0 ]]'; cp $W/settings.keep $H/.claude/settings.json
mv $H/.claude/CLAUDE.md $W/CLAUDE.md.keep; $E memory-sync --no-push
chk "убранный CLAUDE.md уходит из копии" '[[ -z "$(git -C $B ls-files setup/CLAUDE.md)" ]]'; mv $W/CLAUDE.md.keep $H/.claude/CLAUDE.md
mv $H/.local/bin/memory-stale $W/ms.keep; $E memory-sync --no-push
chk "убранная команда уходит из setup/bin" '[[ -z "$(git -C $B ls-files setup/bin/memory-stale)" ]]'; mv $W/ms.keep $H/.local/bin/memory-stale

H=$W/h14; mkdir -p $H/.config/agent-memory-kit $H/oldmem $H/p; E=$(env_for $H)
printf -- '# old\n' > $H/oldmem/MEMORY.md
printf 'BRAIN_DIR="$HOME/agent-brain"\nMEM_DIR="$HOME/oldmem"\n' > $H/.config/agent-memory-kit/env
(cd $KIT && $E ./install.sh >/dev/null 2>&1)
chk "MEM_DIR=\"\$HOME/...\" первой версии раскрыт и попал в список" 'grep -qxF "$H/oldmem" $H/.config/agent-memory-kit/projects'
cp $KIT/examples/settings-hooks.json $H/.claude/settings.json
(cd $KIT && $E ./install.sh >/dev/null 2>&1)
n=$(python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); print(sum(len(e["hooks"]) for v in s["hooks"].values() for e in v))' $H/.claude/settings.json)
chk "запись хуков из examples (с ~) не дублируется" '[[ "$n" -eq 6 ]]'
(cd $KIT && $E ./install.sh --project $H/p --remove-global-hooks >/dev/null 2>&1)
chk "--remove-global-hooks снимает и запись с ~" '[[ -f $H/.claude/settings.json ]] && ! grep -qE "guard-bash|memory-find-hook" $H/.claude/settings.json'

H=$W/h15; mkdir -p "$H/проект" $H/real $H/x; ln -s $H/real $H/link; EC="env -i HOME=$H PATH=$H/.local/bin:/usr/bin:/bin"
(cd $KIT && $EC ./install.sh --project "$H/проект" >/dev/null 2>&1)
o=$(cd "$H/проект" && $EC memory-find example 2>&1)
chk "кириллица в пути без UTF-8 локали: установщик и команды - один слаг" '[[ "$o" != *"нет памяти"* ]]'
(cd $KIT && $EC ./install.sh --project $H/link >/dev/null 2>&1)
chk "проект через ссылку: память по реальному пути (как у Claude Code)" '[[ -f $H/.claude/projects/$(echo $H/real | sed "s/[^A-Za-z0-9]/-/g")/memory/MEMORY.md ]]'
o=$(cd $H/link && $EC memory-find example 2>&1)
chk "команды из каталога-ссылки находят эту память" '[[ "$o" != *"нет памяти"* ]]'
LONG=$H/$(printf 'd%.0s' $(seq 1 120))/$(printf 'e%.0s' $(seq 1 120)); mkdir -p $LONG
(cd $KIT && $EC ./install.sh --project $LONG >/dev/null 2>&1)
want=$(node -e 'const p=process.argv[1];let t=0;for(let i=0;i<p.length;i++)t=(t<<5)-t+p.charCodeAt(i)|0;const s=p.replace(/[^a-zA-Z0-9]/g,"-");console.log(s.length<=200?s:s.slice(0,200)+"-"+Math.abs(t).toString(36))' "$LONG" 2>/dev/null)
[[ -z "$want" ]] && want=$(python3 -c '
import sys; p=sys.argv[1]; s="".join(c if c.isascii() and c.isalnum() else "-" for c in p); t=0
for c in p: t=(t*31+ord(c))&0xFFFFFFFF
t=abs(t-(1<<32) if t>=1<<31 else t); d="0123456789abcdefghijklmnopqrstuvwxyz"; b=""
while True:
    t,r=divmod(t,36); b=d[r]+b
    if not t: break
print(s if len(s)<=200 else s[:200]+"-"+b)' "$LONG")
chk "длинный путь: слаг с обрезкой и хешем, как у Claude Code" '[[ -f $H/.claude/projects/$want/memory/MEMORY.md ]]'

M=$H/.claude/projects/$(echo "$H/x" | sed 's/[^A-Za-z0-9]/-/g')/memory; (cd $KIT && $EC ./install.sh --project $H/x >/dev/null 2>&1)
printf -- '---\nname: w\ndescription: w\n---\n' > $M/area-web.md; printf -- '---\nname: ws\ndescription: ws\n---\n' > $M/area-webshop.md
printf -- '---\nname: bad\ndescription: b\nmetadata:\n  verified: 2026-11-31\n---\n' > $M/bad-date.md; echo '- [bad](bad-date.md) - b' >> $M/area-web.md
o=$(cd $H/x && $EC memory-stale web 2>&1)
chk "memory-stale web не берёт area-webshop" '[[ "$o" != *webshop* ]]'
chk "memory-stale: опечатка в дате не роняет отчёт" '[[ "$o" == *bad-date* && "$o" != *Traceback* ]]'
echo '{"база": "postgres"}' > $M/_aliases.json; o1=$(cd $H/x && $EC memory-find база 2>&1)
echo '["x"]' > $M/_aliases.json; o2=$(cd $H/x && $EC memory-find база 2>&1)
chk "_aliases.json неверного вида не роняет поиск" '[[ -n "$o1" && -n "$o2" && "$o1$o2" != *Traceback* ]]'
mkdir -p $H/.claude/projects/z; echo '{"type":"assistant","timestamp":"2026-11-30T10:00:00Z","message":"tool_use"}' > $H/.claude/projects/z/s.jsonl
o=$($EC skills-rotate 2>&1); chk "skills-rotate: message строкой не роняет прогон" '[[ "$o" == *"убрать ("* && "$o" != *Traceback* ]]'
mkdir -p $H/.claude/skills/dup $H/.claude/skills-off/dup
for d in $H/.claude/skills/dup $H/.claude/skills-off/dup; do printf -- '---\nname: dup\ndescription: x\n---\n' > $d/SKILL.md; done
o=$(SKILLS_DAYS=0 $EC skills-rotate --apply 2>&1 | tail -1)
chk "skills-rotate: пропущенный навык не считается перенесённым" '[[ "$o" == *"перенесено 0"* ]]'
G=$H/x/.claude/hooks/guard-bash.py
inp "rg --pre ./x.sh pattern ." | python3 $G 2>/dev/null; r1=$?
python3 - $H/x/.claude/hooks/guard-rules.json <<'PY'
import json,sys; p=sys.argv[1]; s=json.load(open(p)); s["rules"].append({"why":"тест rg","all":["zzforbid"]}); json.dump(s,open(p,"w"))
PY
inp "rg --pre zzforbid x ." | python3 $G 2>/dev/null
chk "rg (--pre запускает программу) не идёт мимо правил" '[[ $? -eq 2 ]]'

echo "== 13. аудит на свежем клоне: корень git, guard по командам, чтение, журнал, MEM_DIR, пропавшая память, настройки проекта, status, /имя"
H=$W/h16; mkdir -p $H/repo/sub; E=$(env_for $H)
git -C $H/repo init -q -b main; git -C $H/repo -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C $H/repo worktree add -q $H/wt -b wt 2>/dev/null
(cd $KIT && $E ./install.sh --project $H/repo/sub > $W/inst16.txt 2>&1)
SR=$(echo $H/repo | sed 's/[^A-Za-z0-9]/-/g'); M=$H/.claude/projects/$SR/memory
chk "--project на подкаталог git: память по корню репозитория (как у Claude Code)" '[[ -f $M/MEMORY.md && ! -e $H/.claude/projects/${SR}-sub ]]'
chk "установщик говорит, что память ставится для корня" 'grep -q "по корню репозитория" $W/inst16.txt'
chk "хук и правила проекта - в подкаталоге" '[[ -f $H/repo/sub/.claude/hooks/guard-rules.json && ! -e $H/repo/.claude ]]'
printf -- '---\nname: wombat-note\ndescription: wombat\n---\nwombat\n' > $M/wombat-note.md
o1=$(cd $H/repo/sub && $E memory-find wombat 2>&1); o2=$(cd $H/repo && $E memory-find wombat 2>&1); o3=$(cd $H/wt && $E memory-find wombat 2>&1)
chk "из подкаталога, корня и worktree команды берут одну память" '[[ "$o1" == *wombat-note* && "$o2" == *wombat-note* && "$o3" == *wombat-note* ]]'
oh=$(echo '{"prompt":"wombat crash","session_id":"s16'$$$RANDOM'","cwd":"'$H/repo/sub'"}' | $E memory-find-hook)
chk "хук подсказок из подкаталога находит память корня" '[[ "$oh" == *wombat-note* ]]'
r=$(cd $KIT && $E ./install.sh --project $H/repo/sub 2>&1)
chk "повторная установка на подкаталог - изменений нет" '[[ "$r" == *"Изменений нет"* ]]'

G=$H/repo/sub/.claude/hooks/guard-bash.py; R=$H/repo/sub/.claude/hooks/guard-rules.json
while IFS= read -r c; do
  inp "$c" | python3 $G 2>/dev/null; chk "проходит: $c" '[[ $? -eq 0 ]]'
done <<'CMDS'
rm -rf dist && git add . && git commit -m build && git push origin main
rm -f old.txt; git push origin main
rm -rf ./build && ls /
rm -r node_modules; cd ~
git push -f origin feature
git push --force-with-lease origin fix-login
git push -u origin feature-fix
git push --follow-tags
grep -rn "rm -rf /" src
CMDS
while IFS= read -r c; do
  inp "$c" | python3 $G 2>/dev/null; chk "блок: $c" '[[ $? -eq 2 ]]'
done <<'CMDS'
git push --force
git push -f
git push -f origin
git push -f origin HEAD
git push -f # потом разберусь
bash -c 'git push -f'
cd repo && git push -f origin main
(cd /tmp && rm -rf ~)
x=$(rm -rf /)
make clean; rm -rf / ; echo done
CMDS
cp $R $R.orig
setr() { python3 -c 'import json,sys; p=sys.argv[1]; s=json.load(open(p)); exec(sys.argv[2]); json.dump(s,open(p,"w"))' $R "$1"; }
setr 's["rules"].append({"why":"секреты","also_reads":True,"all":["\\.env\\b"]}); s["rules"].append({"why":"без флага","all":["zzplain"]})'
inp "cat .env" | python3 $G 2>/dev/null; r1=$?; inp "head -5 .env" | python3 $G 2>/dev/null; r2=$?; inp "grep -r PASSWORD .env" | python3 $G 2>/dev/null; r3=$?
chk "правило с also_reads ловит cat, head, grep" '[[ $r1 -eq 2 && $r2 -eq 2 && $r3 -eq 2 ]]'
inp "cat zzplain" | python3 $G 2>/dev/null; r1=$?; inp "less zzplain" | python3 $G 2>/dev/null; r2=$?
chk "правило без also_reads: чтение проходит, остальное - блок" '[[ $r1 -eq 0 && $r2 -eq 2 ]]'
cp $R.orig $R; setr 's["rules"][0]["per_command"]="yes"'; inp "ls" | python3 $G 2>/dev/null
chk "per_command строкой - блок" '[[ $? -eq 2 ]]'; cp $R.orig $R

inp "mysql -h prod-db.example -pS3cretZZ -e 'update t set x=1' # owner-ok: тест" | env -i HOME=$H PATH=/usr/bin:/bin python3 $G 2>/dev/null
L=$H/.cache/agent-memory-kit/guard-bash.log
chk "журнал хука - в ~/.cache, права 600" '[[ -f $L && "$(stat -c %a $L)" == 600 ]] && grep -q OWNER-OK $L'
chk "журнала нет в дереве проекта (и в его git status)" '[[ -z "$(find $H/repo -name "*.log" -not -path "*/.git/*")" ]] && ! git -C $H/repo status --short --untracked-files=all | grep -q "\.log"'
chk "в наборе нет закоммиченных журналов" '[[ -z "$(ls $KIT/hooks/*.log 2>/dev/null)" ]] || grep -qx "\*.log" $KIT/.gitignore'
touch $H/repo/sub/.claude/hooks/guard-bash.log; r=$(cd $KIT && $E ./install.sh --project $H/repo/sub 2>&1)
chk "установщик предупреждает о старом журнале рядом с хуком" '[[ "$r" == *"старый журнал"* ]]'

o=$(cd $H/repo && $E MEM_DIR=$W/net-takogo memory-find wombat 2>&1); r1=$?
o2=$(cd $H/repo && $E MEM_DIR=$W/net-takogo memory-stale 2>&1); r2=$?
o3=$(cd $H/repo && $E MEM_DIR=$W/net-takogo memory-find --selftest 2>&1); r3=$?
o4=$(cd $H/repo && $E MEM_DIR=$W/net-takogo memory-lint 2>&1); r4=$?
chk "неверный MEM_DIR: поиск, сверка, selftest и lint отказывают" '[[ $r1 -ne 0 && $r2 -ne 0 && $r3 -ne 0 && $r4 -ne 0 && "$o$o2$o3" != *"ничего не найдено"* && "$o3" != *OK* && "$o2" == *"нет MEMORY.md"* ]]'
oh=$(echo '{"prompt":"wombat crash","session_id":"s16b'$$$RANDOM'","cwd":"'$H/repo'"}' | $E MEM_DIR=$W/net-takogo memory-find-hook 2>&1); rh=$?
chk "неверный MEM_DIR: хук подсказок молчит и не мешает" '[[ $rh -eq 0 && -z "$oh" ]]'

printf -- '---\nname: live-note\ndescription: kangaroo живая\n---\nkangaroo. В тексте пример поля:\n  status: archive\n' > $M/live-note.md
printf -- '---\nname: arch-note\ndescription: kangaroo архив\nmetadata:\n  status: "archive"\n---\nkangaroo\n' > $M/arch-note.md
o=$(cd $H/repo && $E memory-find kangaroo 2>&1)
l=$(grep "^live-note" <<<"$o"); chk "memory-find: status в тексте заметки - не статус" '[[ -n "$l" && "$l" != *archive\]* ]]'
chk "memory-find: status в кавычках понят" '[[ "$(grep "^arch-note" <<<"$o")" == *" archive]"* ]]'

H=$W/h17; mkdir -p $H/p; E=$(env_for $H); B=$H/agent-brain
(cd $KIT && $E ./install.sh >/dev/null 2>&1 && $E ./install.sh --project $H/p >/dev/null 2>&1)
MH=$H/.claude/projects/$(echo $H | sed 's/[^A-Za-z0-9]/-/g')/memory; SP=$(echo $H/p | sed 's/[^A-Za-z0-9]/-/g'); MP=$H/.claude/projects/$SP/memory
echo '{"rules":[{"why":"моё правило","all":["my-prod-zz"]}]}' > $H/p/.claude/hooks/guard-rules.json
echo "старый журнал" > $H/p/.claude/hooks/guard-bash.log
$E memory-sync --no-push; rc=$?
chk "настройки проекта в копии: правила, хук, CLAUDE.md, hooks из settings.local" '[[ $rc -eq 0 ]] && git -C $B grep -q my-prod-zz HEAD -- setup/projects/$SP/hooks/guard-rules.json && [[ -n "$(git -C $B ls-files setup/projects/$SP/CLAUDE.md setup/projects/$SP/hooks/guard-bash.py)" ]] && grep -q guard-bash $B/setup/projects/$SP/settings.local.hooks.json'
chk "журнал хука проекта в копию не идёт" '[[ -z "$(git -C $B ls-files | grep "\.log$")" ]]'
N=$W/h17r; mkdir -p $N/p/.claude; rsync -a --exclude='settings.local*' $B/setup/projects/$SP/ $N/p/.claude/
chk "правила проекта восстанавливаются из копии" 'cmp -s $H/p/.claude/hooks/guard-rules.json $N/p/.claude/hooks/guard-rules.json'
mv $MP/MEMORY.md $W/MEMORY.md.p17
printf -- '---\nname: after\ndescription: a\n---\nпосле пропажи\n' > $MH/after-note.md
$E memory-sync --no-push 2>/dev/null; rc=$?
chk "пропал MEMORY.md проекта из списка: код 1 и ошибка в журнале" '[[ $rc -ne 0 ]] && grep -q "ОШИБКА: нет памяти" $H/.cache/agent-memory-kit/memory-sync.log'
chk "копия пропавшей памяти и настроек проекта не удалена" '[[ -n "$(git -C $B ls-tree -r --name-only HEAD memory/$SP/MEMORY.md)" && -n "$(git -C $B ls-tree -r --name-only HEAD setup/projects/$SP/hooks/guard-rules.json)" ]]'
chk "остальное при этом собрано" '[[ -n "$(git -C $B ls-tree -r --name-only HEAD | grep after-note)" ]]'
P=$H/.config/agent-memory-kit/projects; grep -vxF "$MP" $P > $P.new; mv $P.new $P
$E memory-sync --no-push; rc=$?
chk "строка проекта убрана из списка: код 0, копия проекта ушла" '[[ $rc -eq 0 && -z "$(git -C $B ls-tree -r --name-only HEAD | grep -- "$SP/")" ]]'

mkdir -p $H/.claude/skills/slashed $H/.claude/skills/unslashed $H/.claude/skills-off $H/.claude/projects/w; D=$(date +%F)
for s in slashed unslashed; do printf -- '---\nname: %s\ndescription: x\n---\n' $s > $H/.claude/skills/$s/SKILL.md; done
python3 - $H "$D" "$(date -d '-20 days' +%F)" <<'PY'
import json, sys
H, d, old = sys.argv[1:4]
json.dump({"seen": {"slashed": old, "unslashed": old}}, open(H + "/.claude/skills-off/skills-rotate.json", "w"))
row = {"type": "user", "timestamp": d + "T10:00:00Z",
       "message": {"role": "user", "content": "<command-name>/slashed</command-name>\n            <command-message>slashed</command-message>\n            <command-args></command-args>"}}
open(H + "/.claude/projects/w/s.jsonl", "w").write(json.dumps(row) + "\n")
PY
o=$($E skills-rotate)
chk "skills-rotate: навык, вызванный человеком через /имя, засчитан" '[[ "$o" == *"slashed $D"* ]]'
chk "skills-rotate: навык без вызовов при этом уходит" '[[ "$o" == *"убрать (1): unslashed"* ]]'

echo "== 14. живой прогон: словоформы в поиске, навыки учётной записи (skills/synced) не идут в копию"
H=$W/h18; mkdir -p $H; E=$(env_for $H); B=$H/agent-brain
(cd $KIT && $E ./install.sh >/dev/null 2>&1)
M=$H/.claude/projects/$(echo $H | sed 's/[^A-Za-z0-9]/-/g')/memory
printf -- '---\nname: kanal-note\ndescription: резервный канал склада на Лесной - модем в серверной\n---\nмодем стоит в серверной\n' > $M/kanal-note.md
o1=$(cd $H && $E memory-find модемы 2>&1); o2=$(cd $H && $E memory-find Лесная 2>&1); o3=$(cd $H && $E memory-find серверную 2>&1)
chk "memory-find: «модемы» находит «модем», «Лесная» - «Лесной», «серверную» - «серверной»" '[[ "$o1" == *kanal-note* && "$o2" == *kanal-note* && "$o3" == *kanal-note* ]]'
o=$(cd $H && $E memory-find мода 2>&1)
chk "memory-find: короткое слово не режется («мода» не находит «модем»)" '[[ "$o" != *kanal-note* ]]'
oh=$(echo '{"prompt":"какие модемы стоят","session_id":"s18'$$$RANDOM'","cwd":"'$H'"}' | $E memory-find-hook)
chk "хук подсказок находит заметку по другой форме слова" '[[ "$oh" == *kanal-note* ]]'
mkdir -p $H/.claude/skills/synced/acc1/pdf $H/.claude/skills/mine
echo '{}' > $H/.claude/skills/synced/acc1/manifest.json; echo "чужой навык" > $H/.claude/skills/synced/acc1/pdf/SKILL.md
printf -- '---\nname: mine\ndescription: x\n---\n' > $H/.claude/skills/mine/SKILL.md
$E memory-sync --no-push; rc=$?
chk "memory-sync: skills/synced в копию не идёт, свой навык идёт" '[[ $rc -eq 0 && -z "$(git -C $B ls-files skills/on/synced)" && -n "$(git -C $B ls-files skills/on/mine/SKILL.md)" ]]'
mkdir -p $B/skills/on/synced/old; echo x > $B/skills/on/synced/old/f; git -C $B add -A >/dev/null 2>&1; git -C $B -c user.name=t -c user.email=t@t commit -q -m old
$E memory-sync --no-push; rc=$?
chk "memory-sync: попавший раньше skills/synced из копии убирается" '[[ $rc -eq 0 && ! -e $B/skills/on/synced && -z "$(git -C $B ls-tree -r --name-only HEAD skills/on/synced)" ]]'

echo "== 15. хук PreCompact: ставится, регистрируется, свой текст не затирается, идёт в копию"
H=$W/h19; mkdir -p $H/p; E=$(env_for $H); B=$H/agent-brain
(cd $KIT && $E ./install.sh >/dev/null 2>&1)
P=$H/.claude/hooks/precompact-hint.sh
o=$(echo '{"trigger":"auto"}' | $P)
chk "precompact-hint.sh поставлен и печатает указания для сводки" '[[ -x $P && "$o" == *"В сводке"* ]]'
n=$(python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); print(sum(1 for e in s["hooks"].get("PreCompact",[]) for h in e["hooks"] if "precompact-hint.sh" in h["command"]))' $H/.claude/settings.json)
chk "PreCompact зарегистрирован в settings один раз" '[[ "$n" -eq 1 ]]'
echo 'echo "мой текст сводки"' > $P; r=$(cd $KIT && $E ./install.sh 2>&1)
n=$(python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); print(sum(len(e["hooks"]) for e in s["hooks"].get("PreCompact",[])))' $H/.claude/settings.json)
chk "повторная установка: свой текст хука цел, записи не двоятся" '[[ "$r" == *"Изменений нет"* && "$n" -eq 2 ]] && grep -q "мой текст" $P'
(cd $KIT && $E ./install.sh --project $H/p >/dev/null 2>&1)
chk "--project: хук и запись PreCompact - в проекте" '[[ -x $H/p/.claude/hooks/precompact-hint.sh ]] && grep -q "precompact-hint" $H/p/.claude/settings.local.json'
r=$(cd $KIT && $E ./install.sh --project $H/p --remove-global-hooks 2>&1)
chk "--remove-global-hooks убирает и PreCompact из общего settings" '! grep -q "precompact-hint" $H/.claude/settings.json'
$E memory-sync --no-push; rc=$?
chk "хук PreCompact в копии: общий и проекта" '[[ $rc -eq 0 && -n "$(git -C $B ls-files setup/hooks/precompact-hint.sh)" && -n "$(git -C $B ls-files "setup/projects/*/hooks/precompact-hint.sh")" ]]'

echo "== 16. общий модуль, английские окончания, сверка с Claude Code (--compat)"
H=$W/h20; mkdir -p $H/p; E=$(env_for $H)
(cd $KIT && $E ./install.sh --project $H/p > $W/inst20.txt 2>&1)
M=$H/.claude/projects/$(echo $H/p | sed 's/[^A-Za-z0-9]/-/g')/memory
printf -- '---\nname: modem-note\ndescription: spare modem and router in the rack\n---\nthe modem is configured\n' > $M/modem-note.md
o1=$(cd $H/p && $E memory-find modems 2>&1); o2=$(cd $H/p && $E memory-find routers 2>&1); o3=$(cd $H/p && $E memory-find configuring 2>&1)
chk "memory-find: modems находит modem, routers - router, configuring - configured" '[[ "$o1" == *modem-note* && "$o2" == *modem-note* && "$o3" == *modem-note* ]]'
o=$(cd $H/p && $E memory-find mods 2>&1)
chk "memory-find: короткое английское слово не режется (mods не находит modem)" '[[ "$o" != *modem-note* ]]'
chk "модуль memkit_common.py стоит рядом с командами" '[[ -x $H/.local/bin/memkit_common.py ]]'
chk "установщик показал сверку с Claude Code" 'grep -q "каталоги проектов: сессий Claude Code ещё нет" $W/inst20.txt'
o=$(cd $H/p && $E memory-lint --compat 2>&1); rc=$?
chk "--compat без сессий: код 0" '[[ $rc -eq 0 && "$o" == *"сверять не с чем"* ]]'
mkdir -p $H/.claude/projects/-good; echo '{"type":"user","cwd":"/good"}' > $H/.claude/projects/-good/s.jsonl
mkdir -p $H/.claude/projects/odd_name; printf 'not json\n{"type":"user","cwd":"/some/where"}\n' > $H/.claude/projects/odd_name/s.jsonl
o=$(cd $H/p && $E memory-lint --compat 2>&1); rc=$?
chk "--compat: один каталог по правилу, один нет - код 0, расхождение показано" '[[ $rc -eq 0 && "$o" == *"названо 1, иначе - 1"* && "$o" == *odd_name* ]]'
mv $H/.claude/projects/-good $H/.claude/projects/good_renamed
o=$(cd $H/p && $E memory-lint --compat 2>&1); rc=$?
chk "--compat: ни один каталог не по правилу - код 1" '[[ $rc -eq 1 && "$o" == *"ПРАВИЛО ИМЁН НЕ СХОДИТСЯ"* ]]'
mkdir -p $H/nomem; o=$(cd $H/nomem && $E memory-find modem 2>&1)
chk "отказ «нет памяти» подсказывает про правило имён" '[[ "$o" == *"нет памяти"* && "$o" == *"memory-lint --compat"* ]]'
mv $H/.claude/projects/good_renamed $H/.claude/projects/-good
o=$(cd $H/nomem && $E memory-find modem 2>&1)
chk "правило сходится - обычный отказ без подсказки" '[[ "$o" == *"нет памяти"* && "$o" != *"--compat"* ]]'
$E memory-sync --no-push; chk "модуль идёт в копию setup/bin" '[[ -n "$(git -C $H/agent-brain ls-files setup/bin/memkit_common.py)" ]]'
mv $H/.local/bin/memkit_common.py $W/mc.keep
o=$(cd $H/p && $E memory-find modem 2>&1); rc=$?
chk "без модуля - понятный отказ, а не Traceback" '[[ $rc -ne 0 && "$o" == *"нет memkit_common.py"* && "$o" != *Traceback* ]]'
oh=$(echo '{"prompt":"modem crash","session_id":"s20'$$$RANDOM'","cwd":"'$H/p'"}' | $E memory-find-hook 2>&1)
chk "хук без модуля говорит, чего нет" '[[ "$oh" == *"нет memkit_common.py"* ]]'
mv $W/mc.keep $H/.local/bin/memkit_common.py

echo "== 17. обещания в README: только Linux"
chk "README и README.en не обещают macOS/Darwin/launchd/brew" '! grep -qiE "macos|darwin|launchd|homebrew|brew install" "$KIT/README.md" "$KIT/README.en.md"'
chk "README называет Linux требованием" 'grep -q "Нужны: Linux" "$KIT/README.md" && grep -q "Requirements: Linux" "$KIT/README.en.md"'
echo "== 18. autoMemoryDirectory и документированные переменные каталога"
H=$W/h22; mkdir -p $H/p $H/.claude; E=$(env_for $H)
printf '{"autoMemoryDirectory": "~/custom-mem"}\n' > $H/.claude/settings.json
(cd $KIT && $E ./install.sh --project $H/p > $W/inst18.txt 2>&1); rc=$?
chk "install: память поставлена по autoMemoryDirectory, не по слагу" '[[ $rc -eq 0 && -f $H/custom-mem/MEMORY.md && ! -e $H/.claude/projects/$(echo $H/p | sed "s/[^A-Za-z0-9]/-/g")/memory/MEMORY.md ]]'
chk "install: сказал, откуда взят каталог" 'grep -q "настройка autoMemoryDirectory" $W/inst18.txt'
chk "install: каталог попал в список для memory-sync" 'grep -qxF "$H/custom-mem" $H/.config/agent-memory-kit/projects'
o=$(cd $H/p && $E memory-lint --compat 2>&1)
chk "--compat: источник - настройка" '[[ "$o" == *"источник: настройка autoMemoryDirectory"* ]]'
o=$(cd $H/p && $E memory-find --selftest 2>&1)
chk "memory-find работает по каталогу из настройки" '[[ "$o" == *OK* ]]'
# local старше project
printf '{"autoMemoryDirectory": "~/from-project"}\n' > $H/p/.claude/settings.json
printf '{"autoMemoryDirectory": "~/from-local"}\n' > $H/p/.claude/settings.local.json
(cd $KIT && $E ./install.sh --project $H/p >/dev/null 2>&1)
chk "настройка проекта local старше project" '[[ -f $H/from-local/MEMORY.md && ! -e $H/from-project ]]'
# относительный путь не берётся (Claude Code такое не примет)
H=$W/h23; mkdir -p $H/p $H/.claude; E=$(env_for $H)
printf '{"autoMemoryDirectory": "mem/relative"}\n' > $H/.claude/settings.json
o=$(cd $KIT && $E ./install.sh --project $H/p 2>&1)
chk "относительный autoMemoryDirectory не взят, память по слагу" '[[ -f $H/.claude/projects/$(echo $H/p | sed "s/[^A-Za-z0-9]/-/g")/memory/MEMORY.md ]]'
chk "и об этом сказано" 'grep -q "не абсолютный" <<<"$o"'
# документированные переменные
H=$W/h24; mkdir -p $H/p $H/.claude; E=$(env_for $H)
(cd $KIT && env -i HOME=$H PATH=$H/.local/bin:/usr/bin:/bin CLAUDE_CONFIG_DIR=$H/altconfig ./install.sh --project $H/p >/dev/null 2>&1)
chk "CLAUDE_CONFIG_DIR: каталог проекта взят из другой базы" '[[ -f $H/altconfig/projects/$(echo $H/p | sed "s/[^A-Za-z0-9]/-/g")/memory/MEMORY.md ]]'
H=$W/h25; mkdir -p $H/p; E=$(env_for $H)
(cd $KIT && env -i HOME=$H PATH=$H/.local/bin:/usr/bin:/bin CLAUDE_CONFIG_DIR=$H/altconfig CLAUDE_CODE_PROJECT_DIR_NAME=shop ./install.sh --project $H/p >/dev/null 2>&1)
chk "CLAUDE_CODE_PROJECT_DIR_NAME вместе с CLAUDE_CONFIG_DIR: имя каталога проекта задано переменной" '[[ -f $H/altconfig/projects/shop/memory/MEMORY.md ]]'
(cd $KIT && env -i HOME=$H PATH=$H/.local/bin:/usr/bin:/bin CLAUDE_CODE_PROJECT_DIR_NAME=shop ./install.sh --project $H/p >/dev/null 2>&1)
chk "CLAUDE_CODE_PROJECT_DIR_NAME без CLAUDE_CONFIG_DIR не действует (как в документации)" '[[ ! -e $H/.claude/projects/shop ]]'
# MEM_DIR старше настройки, autoMemoryEnabled=false предупреждает
H=$W/h26; mkdir -p $H/p $H/.claude $H/manual; E=$(env_for $H)
printf '{"autoMemoryDirectory": "~/custom-mem", "autoMemoryEnabled": false}\n' > $H/.claude/settings.json
(cd $KIT && $E ./install.sh --project $H/p >/dev/null 2>&1)
printf -- '---\nname: m\ndescription: d\n---\ntext\n' > $H/manual/MEMORY.md
o=$(cd $H/p && env -i HOME=$H PATH=$H/.local/bin:/usr/bin:/bin MEM_DIR=$H/manual memory-lint --compat 2>&1)
chk "--compat: MEM_DIR старше настройки" '[[ "$o" == *"источник: MEM_DIR"* ]]'
chk "--compat: autoMemoryEnabled=false назван вслух" '[[ "$o" == *"autoMemoryEnabled=false"* ]]'
chk "--compat: сказано, что по документации, а что по коду" '[[ "$o" == *"по документации Claude Code"* && "$o" == *"может измениться"* ]]'

echo "== 19. rules-check (остановка /compact без записи в память, текстовые правила) и memory-new"
H=$W/h30; mkdir -p $H/p; E=$(env_for $H)
(cd $KIT && $E ./install.sh --project $H/p > $W/inst30.txt 2>&1)
M=$H/.claude/projects/$(echo $H/p | sed 's/[^A-Za-z0-9]/-/g')/memory; RC=$H/.local/bin/rules-check; SF=$H/p/.claude/settings.local.json
o=$($E $RC --selftest 2>&1); chk "rules-check --selftest проходит" '[[ "$o" == *"15 из 15"* ]]'
n=$(python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); print(" ".join("%s=%d" % (ev, sum(1 for e in s["hooks"].get(ev,[]) for h in e["hooks"] if "rules-check" in h["command"])) for ev in ("PreToolUse","Stop","PreCompact")))' $SF)
chk "rules-check зарегистрирован на три события по одному разу" '[[ "$n" == "PreToolUse=1 Stop=1 PreCompact=1" ]]'
chk "у rules-check нет onFailure: сбой хука работу не блокирует" '! python3 -c "import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if any(\"onFailure\" in h for v in s[\"hooks\"].values() for e in v for h in e[\"hooks\"] if \"rules-check\" in h[\"command\"]) else 1)" $SF'
chk "пример правил поставлен рядом с хуками проекта" '[[ -f $H/p/.claude/hooks/rules-check.json ]]'
r=$(cd $KIT && $E ./install.sh --project $H/p 2>&1); chk "повторная установка с rules-check: изменений нет" '[[ "$r" == *"Изменений нет"* ]]'
# журнал сессии: реплики человека и запись в память
J=$W/j30.jsonl
u() { printf '{"type":"user","message":{"content":"сделай %s"}}\n' "$1"; }
note() { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"%s/a.md"}}]}}\n' "$M"; }
hook() { (cd $H/p && $E CLAUDE_PROJECT_DIR=$H/p $RC 2>&1); }
{ u 1; u 2; } > $J
echo '{"hook_event_name":"PreCompact","trigger":"manual","transcript_path":"'$J'","cwd":"'$H/p'"}' | hook >/dev/null; rc=$?
chk "ручной /compact после 2 реплик без записи проходит" '[[ $rc -eq 0 ]]'
u 3 >> $J
o=$(echo '{"hook_event_name":"PreCompact","trigger":"manual","transcript_path":"'$J'","cwd":"'$H/p'"}' | hook); rc=$?
chk "ручной /compact после 3 реплик без записи остановлен кодом 2" '[[ $rc -eq 2 && "$o" == *"/compact остановлен"* ]]'
chk "остановка записана в журнал срабатываний" 'grep -q "PreCompact ручное сжатие остановлено" $H/.cache/agent-memory-kit/rules-check.log'
echo '{"hook_event_name":"PreCompact","trigger":"auto","transcript_path":"'$J'","cwd":"'$H/p'"}' | hook >/dev/null; rc=$?
chk "автоматическое сжатие не останавливается" '[[ $rc -eq 0 ]]'
chk "--unsaved считает реплики без записи" '[[ "$($E $RC --unsaved $J)" == 3 ]]'
note >> $J; u 4 >> $J
echo '{"hook_event_name":"PreCompact","trigger":"manual","transcript_path":"'$J'","cwd":"'$H/p'"}' | hook >/dev/null; rc=$?
chk "после записи в память /compact проходит" '[[ $rc -eq 0 ]]'
chk "--unsaved дочитывает только новое и сбрасывает счёт" '[[ "$($E $RC --unsaved $J)" == 1 ]]'
{ u 5; u 6; } >> $J
printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"rules-check --nothing-to-save \\"только вопросы\\""}}]}}\n' >> $J
echo '{"hook_event_name":"PreCompact","trigger":"manual","transcript_path":"'$J'","cwd":"'$H/p'"}' | hook >/dev/null; rc=$?
chk "отметка «записывать нечего» снимает остановку" '[[ $rc -eq 0 ]]'
o=$($E $RC --nothing-to-save 2>&1); rc=$?; chk "--nothing-to-save без причины - отказ" '[[ $rc -eq 2 ]]'
echo '{"hook_event_name":"PreCompact","trigger":"manual","transcript_path":"'$W/net-zhurnala.jsonl'"}' | hook >/dev/null; rc=$?
chk "нет журнала сессии - не блокирует" '[[ $rc -eq 0 ]]'
echo 'не json' | hook >/dev/null; rc=$?; chk "кривой вход хука - не блокирует" '[[ $rc -eq 0 ]]'
# текстовые правила: по умолчанию выключены
tw() { echo '{"hook_event_name":"PreToolUse","tool_name":"'$1'","tool_input":'"$2"',"cwd":"'$H/p'"}' | hook; }
tw Write '{"file_path":"/x/a.md","content":"слово ZAPRET тут"}' >/dev/null; rc=$?
chk "без включённых правил запись проходит" '[[ $rc -eq 0 ]]'
cat > $H/p/.claude/hooks/rules-check.json <<'JSON'
{"max_turns_without_note": 2, "text_rules": [
  {"why": "слово ZAPRET запрещено", "pattern": "ZAPRET", "where": ["file", "command", "answer"], "skip_paths": "/vendor/", "allow_mark": "# rule-ok"},
  {"enabled": false, "why": "выключенное правило", "pattern": "VYKL"}]}
JSON
o=$(tw Write '{"file_path":"/x/a.md","content":"слово ZAPRET тут"}'); rc=$?
chk "своё правило: Write с запретным текстом - блок с причиной" '[[ $rc -eq 2 && "$o" == *"слово ZAPRET запрещено"* ]]'
tw Edit '{"file_path":"/x/a.md","old_string":"ZAPRET","new_string":"хорошо"}' >/dev/null; rc=$?
chk "Edit: запретное только в старом тексте - пропуск" '[[ $rc -eq 0 ]]'
tw Write '{"file_path":"/x/vendor/a.md","content":"ZAPRET"}' >/dev/null; r1=$?
tw Write '{"file_path":"/x/a.md","content":"VYKL"}' >/dev/null; r2=$?
chk "skip_paths и выключенное правило - пропуск" '[[ $r1 -eq 0 && $r2 -eq 0 ]]'
tw Bash '{"command":"echo ZAPRET"}' >/dev/null; r1=$?; tw Bash '{"command":"echo ZAPRET # rule-ok"}' >/dev/null; r2=$?
chk "Bash: блок, с пометкой allow_mark - пропуск" '[[ $r1 -eq 2 && $r2 -eq 0 ]]'
o=$(echo '{"hook_event_name":"Stop","last_assistant_message":"вот ZAPRET в ответе","cwd":"'$H/p'"}' | hook)
chk "Stop: ответ с запретным текстом возвращается агенту" '[[ "$o" == *"\"decision\": \"block\""* && "$o" == *"слово ZAPRET запрещено"* ]]'
o=$(echo '{"hook_event_name":"Stop","stop_hook_active":true,"last_assistant_message":"вот ZAPRET","cwd":"'$H/p'"}' | hook)
chk "Stop: второй раз ответ не держит" '[[ -z "$o" ]]'
o=$(printf '%s' '{"hook_event_name":"Stop","last_assistant_message":"пример:\n```\nZAPRET\n```\nконец","cwd":"'$H/p'"}' | hook)
chk "Stop: запретное внутри блока кода не считается" '[[ -z "$o" ]]'
{ u 1; u 2; } > $J
echo '{"hook_event_name":"PreCompact","trigger":"manual","transcript_path":"'$J'","cwd":"'$H/p'"}' | hook >/dev/null; rc=$?
chk "max_turns_without_note из настроек (2) действует" '[[ $rc -eq 2 ]]'
echo '{"text_rules": [{"why": "x", "pattern": "("}]}' > $H/p/.claude/hooks/rules-check.json
o=$(tw Write '{"file_path":"/x/a.md","content":"ZAPRET"}'); rc=$?
chk "ошибка в rules-check.json: не блокирует, но говорит" '[[ $rc -ne 2 && "$o" == *"не разобрано"* ]]'
o=$(cd $H/p && $E CLAUDE_PROJECT_DIR=$H/p $RC --check-config 2>&1); rc=$?
chk "--check-config: код 1 и причина" '[[ $rc -eq 1 && "$o" == *"правило 1"* ]]'
o=$(cd $H/p && $E CLAUDE_PROJECT_DIR=$H/p memory-lint 2>&1)
chk "memory-lint предупреждает об ошибке в rules-check.json" '[[ "$o" == *"текстовые правила не действуют"* ]]'
cp $KIT/hooks/rules-check.json $H/p/.claude/hooks/rules-check.json
o=$(cd $H/p && $E CLAUDE_PROJECT_DIR=$H/p $RC --check-config 2>&1); rc=$?
chk "пример правил из набора разбирается, оба правила выключены" '[[ $rc -eq 0 && "$o" == *"текстовых правил 0"* ]]'
# memory-new
o=$(cd $H/p && printf '**Факт:** бэкап в 03:00\n' | $E memory-new backup-time --desc "Когда идёт бэкап базы" --type project --area area-example --title "Время бэкапа" --hook "перед правкой схемы" --verified today 2>&1); rc=$?
chk "memory-new: заметка создана, lint чист" '[[ $rc -eq 0 && -f $M/backup-time.md && "$o" == *"замечаний нет"* ]]'
chk "memory-new: паспорт с description, type и verified" 'grep -q "^description: \"Когда идёт бэкап базы\"$" $M/backup-time.md && grep -q "^  type: project$" $M/backup-time.md && grep -q "^  verified: $(date +%F)$" $M/backup-time.md'
chk "memory-new: строка в индексе области" 'grep -qxF -- "- [Время бэкапа](backup-time.md) - перед правкой схемы" $M/area-example.md'
o=$(cd $H/p && $E memory-find бэкап 2>&1); chk "memory-new: заметку находит memory-find" '[[ "$o" == *backup-time.md* ]]'
before=$(cat $M/area-example.md)
o=$(cd $H/p && echo текст | $E memory-new backup-time --desc d --type project --area area-example --title t 2>&1); r1=$?
o2=$(cd $H/p && echo текст | $E memory-new other-note --desc d --type project --area area-net-takogo --title t 2>&1); r2=$?
o3=$(cd $H/p && $E memory-new empty-note --desc d --type project --area area-example --title t </dev/null 2>&1); r3=$?
o4=$(cd $H/p && echo текст | $E memory-new Bad_Name --desc d --type project --area area-example --title t 2>&1); r4=$?
chk "memory-new: занятое имя, нет индекса, пустой текст, кривое имя - отказ" '[[ $r1 -ne 0 && $r2 -ne 0 && $r3 -ne 0 && $r4 -ne 0 && "$o" == *"уже есть"* && "$o2" == *"нет индекса"* && "$o3" == *"пустой текст"* ]]'
chk "memory-new: при отказе ничего не записано" '[[ "$(cat $M/area-example.md)" == "$before" && ! -e $M/other-note.md && ! -e $M/empty-note.md ]]'
printf '{"type":"user","message":{"content":"а"}}\n{"type":"user","message":{"content":"б"}}\n{"type":"user","message":{"content":"в"}}\n{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"memory-new x --desc d --type project --area area-example --title t <<TXT"}}]}}\n' > $J
echo '{"hook_event_name":"PreCompact","trigger":"manual","transcript_path":"'$J'","cwd":"'$H/p'"}' | hook >/dev/null; rc=$?
chk "команда memory-new в журнале считается записью в память" '[[ $rc -eq 0 ]]'
$E memory-sync --no-push; chk "rules-check, memory-new и правила идут в копию" '[[ -n "$(git -C $H/agent-brain ls-files setup/bin/rules-check)" && -n "$(git -C $H/agent-brain ls-files setup/bin/memory-new)" && -n "$(git -C $H/agent-brain ls-files "setup/projects/*/hooks/rules-check.json")" ]]'
(cd $KIT && $E ./install.sh --project $H/p --remove-global-hooks >/dev/null 2>&1)
H=$W/h31; mkdir -p $H/q; E=$(env_for $H)
(cd $KIT && $E ./install.sh >/dev/null 2>&1 && $E ./install.sh --project $H/q --remove-global-hooks >/dev/null 2>&1)
chk "--remove-global-hooks убирает и rules-check из общего settings" '! grep -q "rules-check" $H/.claude/settings.json'

echo "== 20. две памяти с одинаковым именем родителя: обе в копии, без молчаливого пропуска"
H=$W/h27; E=$(env_for $H); mkdir -p $H/.config/agent-memory-kit
A=$W/lib/work/a/memory; C=$W/lib/other/a/memory; mkdir -p $A $C
printf -- '---\nname: first\ndescription: d\n---\nПЕРВЫЙ\n' > $A/MEMORY.md
printf -- '---\nname: second\ndescription: d\n---\nВТОРОЙ\n' > $C/MEMORY.md
printf '%s\n%s\n' "$A" "$C" > $H/.config/agent-memory-kit/projects
env -i HOME=$H PATH=/usr/bin:/bin LANG=C.UTF-8 "$KIT/bin/memory-sync" --no-push > $W/sync20.txt 2>&1; B=$H/agent-brain
chk "одна память без хуков, команд и CLAUDE.md: код 0 и коммит есть" '[[ -n "$(git -C $B log --oneline 2>/dev/null | head -1)" && -n "$(git -C $B ls-files "memory/a/MEMORY.md")" ]] && ! grep -q "commit не прошёл" $W/sync20.txt'
chk "два каталога с одним именем родителя: в копии оба" '[[ -n "$(grep -rl "ПЕРВЫЙ" $B/memory | head -1)" && -n "$(grep -rl "ВТОРОЙ" $B/memory | head -1)" ]]'
chk "второй каталог получил имя с отпечатком" '[[ $(ls $B/memory | wc -l) -eq 2 && -d $B/memory/a && -n "$(ls -d $B/memory/a-?????? 2>/dev/null)" ]]'
chk "про совпадение сказано человеку, а не только в журнал" 'grep -q "две памяти с именем a" $W/sync20.txt'
printf '%s\n%s\n' "$A" "$A" > $H/.config/agent-memory-kit/projects
$E "$KIT/bin/memory-sync" --no-push >/dev/null 2>&1
chk "один каталог дважды в списке - по-прежнему один в копии, без отпечатка" '[[ $(ls $B/memory | wc -l) -eq 1 && -d $B/memory/a ]]'
printf '%s\n%s\n' "$A" "$C" > $H/.config/agent-memory-kit/projects
$E "$KIT/bin/memory-sync" --no-push >/dev/null 2>&1; $E "$KIT/bin/memory-sync" --no-push >/dev/null 2>&1
chk "повторные прогоны не задваивают и не теряют ни одну память" '[[ $(ls $B/memory | wc -l) -eq 2 && -n "$(git -C $B ls-files "memory/*/MEMORY.md")" ]]'

echo "== 21. аудит 06.12: обходы guard, ключи команд, пустой список проектов, секреты, rules-check, вхолостую"
H=$W/h32; mkdir -p $H/p; E=$(env_for $H)
(cd $KIT && $E ./install.sh --project $H/p > $W/inst32.txt 2>&1)
M=$H/.claude/projects/$(echo $H/p | sed 's/[^A-Za-z0-9]/-/g')/memory
G=$H/p/.claude/hooks/guard-bash.py
for c in "rm -rf //" "rm -rf /." "rm -rf /.." "rm -rf ~/." "rm -rf \$HOME/." "rm -rf /root/." "rm -rf /r*" "rm -rf /.*" \
         "rm -rf \$(echo /)" "rm -rf \"\$(printf /)\"" "rm -rf \`echo /\`" "git push origin :main" "git push origin --delete main" "git push -d origin master" "rm -rf /mnt/*" "rm -rf /run"; do
  # код 2 хук отдаёт и при своём сбое - проверяем ещё и причину: сработало правило, а не авария
  inp "$c" | python3 $G 2>$W/g21.txt; rc=$?
  chk "блок: $c" '[[ $rc -eq 2 ]] && grep -qE "Заблокировано хуком guard-bash: (рекурсивное удаление|удаление ветки)" $W/g21.txt'
done
for c in "rm -rf ~/.cache/foo" "rm -rf ~/.config" "rm -r /tmp/x*" "rm -rf /var/tmp/foo" "rm x.txt; ls \$(pwd)" \
         "git push origin --delete feature-x" "git push origin :feature-main" "ls / && rm -rf ./build" "rm -rf \"\$(mktemp -d)\"" "rm -rf node_modules"; do
  inp "$c" | python3 $G 2>/dev/null; chk "проходит: $c" '[[ $? -eq 0 ]]'
done
chk "без --project установщик предупреждает про домашний каталог" '(cd $KIT && $E ./install.sh --dry-run 2>&1) | grep -q "без --project"'
chk "сверка в конце установки - для поставленного проекта" '! grep -q "для $KIT" $W/inst32.txt && grep -q "Готово" $W/inst32.txt'
# ключи команд: справка - код 0 без действия, неизвестный ключ - отказ
o=$($E memory-sync --help 2>&1); rc=$?
chk "memory-sync --help: справка, ничего не собрано" '[[ $rc -eq 0 && "$o" == *"memory-sync - "* && ! -d $H/agent-brain ]]'
o=$($E memory-sync --bogus 2>&1); rc=$?
chk "memory-sync --bogus: отказ кодом 2, ничего не собрано" '[[ $rc -eq 2 && "$o" == *"неизвестный ключ"* && ! -d $H/agent-brain ]]'
for c in memory-find memory-lint memory-stale memory-new skills-rotate rules-check memory-find-hook; do
  o=$(cd $H/p && $E $c --help 2>&1 </dev/null); rc=$?
  chk "$c --help: код 0 и справка" '[[ $rc -eq 0 && "$o" == *"$c - "* ]]'
done
for c in memory-find memory-lint memory-stale skills-rotate memory-find-hook; do
  o=$(cd $H/p && $E $c --bogus 2>&1 </dev/null); rc=$?
  chk "$c --bogus: отказ" '[[ $rc -ne 0 && "$o" != *Traceback* && ( "$o" == *"неизвестный ключ"* || "$o" == *"неверн"* ) ]]'
done
o=$(cd $H/p && $E memory-new 2>&1 </dev/null); chk "memory-new без аргументов - по-русски" '[[ "$o" == *"не заданы обязательные"* && "$o" != *"required"* ]]'
o=$(cd $H/p && echo "текст" | $E memory-new n32 --desc d --type project --area example --title T32 2>&1)
chk "memory-new --area без префикса area-" '[[ -f $M/n32.md ]] && grep -q "(n32.md)" $M/area-example.md'
# memory-find --selftest без заметок - не OK
EM=$W/empty-mem32; mkdir -p $EM; echo "# M" > $EM/MEMORY.md
o=$($E MEM_DIR=$EM memory-find --selftest 2>&1); rc=$?
chk "memory-find --selftest без заметок - FAIL, а не OK" '[[ $rc -ne 0 && "$o" == *FAIL* ]]'
# memory-lint: проверки индекса и ссылок
printf -- '---\nname: orphan32\ndescription: d\n---\nx\n' > $M/orphan32.md
echo '- [Пропавшая](lost32.md) - x' >> $M/area-example.md
o=$(cd $H/p && $E memory-lint 2>&1)
chk "memory-lint: заметка без строки индекса" '[[ "$o" == *"нет в индексе"*orphan32* ]]'
chk "memory-lint: строка индекса без файла" '[[ "$o" == *"строка индекса без файла"*lost32* ]]'
rm -f $M/orphan32.md; sed -i '/lost32/d' $M/area-example.md
# memory-sync: пустой список проектов не стирает копию
$E memory-sync --no-push >/dev/null 2>&1; B=$H/agent-brain
n0=$(git -C $B ls-files "memory/*" | wc -l)
cp $H/.config/agent-memory-kit/projects $W/projects32.bak; : > $H/.config/agent-memory-kit/projects
o=$($E memory-sync --no-push 2>&1); rc=$?
chk "пустой список проектов: копия не стёрта, код 1" '[[ $n0 -gt 0 && $rc -eq 1 && $(git -C $B ls-files "memory/*" | wc -l) -eq $n0 && -n "$(ls $B/memory)" && "$o" == *"копия не тронута"* ]]'
cp $W/projects32.bak $H/.config/agent-memory-kit/projects
# фильтр секретов: ключ с префиксом и суффиксом, значения с / ( $; ложные - пропуск
i=0
while IFS= read -r line; do i=$((i+1)); printf -- '---\nname: s%d\ndescription: d\n---\n%s\n' $i "$line" > $M/sec32-$i.md; done <<'TXT'
SECRET_KEY=8f3k29dk3kd
API_KEY_PROD=abcd1234efgh
password: Pa55/word!
password: P@ss(word)123
password: $ecretPass99
password: Sha1Secret99
secret_token = abc/def123456789
TXT
j=0
while IFS= read -r line; do j=$((j+1)); printf -- '---\nname: o%d\ndescription: d\n---\n%s\n' $j "$line" > $M/okk32-$j.md; done <<'TXT'
token = os.getenv("TOKEN")
password: ${DB_PASS}
password: $DB_PASSWORD
max_tokens = 16000000
token_count = 16000000
secret: secrets/db.txt
пароль в адресе: proto://user@host/path
token: authentication-flow-explained
TXT
$E memory-sync --no-push >/dev/null 2>&1
n=$(git -C $B ls-files "memory/*/sec32-*" | wc -l); chk "секреты с префиксом, суффиксом и / ( \$ вырезаны (7)" '[[ $(grep -c "sec32-" $B/SECRETS-REMOVED.md) -eq 7 && $n -eq 0 ]]'
n=$(git -C $B ls-files "memory/*/okk32-*" | wc -l); chk "переменные, вызовы, числа, пути, адреса и слова через дефис - не секрет (8)" '[[ $n -eq 8 ]]'
rm -f $M/sec32-* $M/okk32-*
# rules-check: перенаправление в /dev/null и 2>&1 - не запись в память
RC=$H/.local/bin/rules-check
bash_cmd() { python3 -c 'import json,sys; print(json.dumps({"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":sys.argv[1]}}]}}))' "$1"; }
k=0   # --unsaved помнит прочитанное по имени журнала - у каждого случая свой журнал
for c in "grep x $M/a.md 2>/dev/null" "cat $M/a.md 2>&1" "ls $M/ > /dev/null"; do
  k=$((k+1)); J=$W/j32-$k.jsonl; { u 1; u 2; bash_cmd "$c"; u 3; } > $J
  chk "rules-check: «$c» - не запись" '[[ "$($E $RC --unsaved $J)" == 3 ]]'
done
J=$W/j32-w.jsonl; { u 1; u 2; bash_cmd "echo x >> $M/a.md 2>/dev/null"; u 3; } > $J
chk "rules-check: дописывание в файл памяти - запись" '[[ "$($E $RC --unsaved $J)" == 1 ]]'
# skills-rotate: вхолостую ничего не пишет, --back возвращает
H=$W/h33; mkdir -p $H/.claude/skills/s1 $H/.claude/skills-off/s2; E=$(env_for $H)
printf -- '---\nname: s1\ndescription: d\n---\n' > $H/.claude/skills/s1/SKILL.md; printf -- '---\nname: s2\ndescription: d\n---\n' > $H/.claude/skills-off/s2/SKILL.md
mv $H/.claude/skills-off $W/off33
o=$($E $KIT/bin/skills-rotate 2>&1); rc=$?
chk "skills-rotate вхолостую: ни состояния, ни каталога skills-off" '[[ $rc -eq 0 && "$o" == *"убрать ("* && ! -e $H/.claude/skills-off ]]'
mv $W/off33 $H/.claude/skills-off
o=$($E $KIT/bin/skills-rotate --back s2 2>&1); rc=$?
chk "skills-rotate --back: навык вернулся в список" '[[ $rc -eq 0 && -f $H/.claude/skills/s2/SKILL.md && ! -e $H/.claude/skills-off/s2 ]] && grep -q "\"s2\"" $H/.claude/skills-off/skills-rotate.json'

echo; echo "ИТОГ: прошло $pass, не прошло $fail"
[[ $fail -eq 0 ]] || exit 1      # провал виден и по коду выхода, а не только по строке
