#!/usr/bin/env python3
# Хук PreToolUse для Bash: блокирует команды, которые вы запретили агенту.
# Правила - в guard-rules.json рядом (регулярные выражения). Хук видит только
# текст команды: вызов изнутри скрипта он не поймает. Это ремень, а не замок.
#
# Разрешение человека на конкретное действие - пометка в команде
# «# owner-ok: <что разрешено>». Такие запуски пишутся в журнал guard-bash.log.
# Агенту в CLAUDE.md: ставить пометку только после прямого слова человека.
import datetime
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
RULES_FILE = os.path.join(HERE, "guard-rules.json")
LOG = os.path.join(HERE, "guard-bash.log")


def log(line):
    try:
        with open(LOG, "a") as f:
            f.write(datetime.datetime.now().strftime("%F %T ") + line + "\n")
    except OSError:
        pass


def matches(rule, cmd):
    """Все шаблоны all - есть в команде, ни одного из none - нет."""
    if not all(re.search(p, cmd, re.I) for p in rule.get("all", [])):
        return False
    return not any(re.search(p, cmd, re.I) for p in rule.get("none", []))


def main():
    try:
        data = json.load(sys.stdin)
        rules = json.load(open(RULES_FILE, encoding="utf-8")).get("rules", [])
    except Exception:
        return 0                       # нет правил или кривой вход - не мешаем работе
    if data.get("tool_name") != "Bash":
        return 0
    cmd = (data.get("tool_input") or {}).get("command") or ""
    # Чтение одной командой (grep по исходникам) - не действие.
    if re.match(r"\s*(grep|rg|cat|less|head|tail|wc|sed\s+-n)\b", cmd) and not re.search(r"[|;&<>`$]", cmd):
        return 0
    for rule in rules:
        if not matches(rule, cmd):
            continue
        why = rule.get("why", "запрещённая команда")
        ok = re.search(r"#\s*owner-ok:\s*(\S.*)", cmd)
        if ok:
            log("OWNER-OK [%s] %s :: %s" % (why, ok.group(1)[:200], cmd[:300].replace("\n", " ")))
            return 0
        log("BLOCK [%s] %s" % (why, cmd[:300].replace("\n", " ")))
        print("Заблокировано хуком guard-bash: %s. Нужно разрешение человека на это конкретное "
              "действие; после него добавить в команду «# owner-ok: <что разрешено>»." % why, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
