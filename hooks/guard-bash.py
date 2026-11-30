#!/usr/bin/env python3
# Хук PreToolUse для Bash: блокирует команды, которые вы запретили агенту.
# Правила - в guard-rules.json рядом (регулярные выражения).
#
# Это предохранитель от случайной опасной команды, а НЕ контроль доступа:
# - хук видит только текст команды: вызов изнутри скрипта, другой инструмент
#   (Write, Edit) или хитро собранная строка мимо него пройдут;
# - пометку «# owner-ok: <что разрешено>» агент технически может поставить сам.
#   Она пишется в журнал guard-bash.log, а правило «ставить только после слова
#   человека» держится на инструкции агенту. Не нужна - "allow_owner_ok": false
#   в guard-rules.json.
# Настоящий запрет - права в системе: отдельный пользователь, нет ключей, нет доступа.
#
# Ошибка чтения правил или входа - команда блокируется (лучше остановиться, чем
# молча пропустить всё): почините guard-rules.json.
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


def block(why, cmd):
    log("BLOCK [%s] %s" % (why[:200], cmd[:300].replace("\n", " ")))
    print("Заблокировано хуком guard-bash: %s" % why, file=sys.stderr)
    return 2


def matches(rule, cmd):
    """Все шаблоны all - есть в команде, ни одного из none - нет."""
    if not all(re.search(p, cmd, re.I) for p in rule.get("all", [])):
        return False
    return not any(re.search(p, cmd, re.I) for p in rule.get("none", []))


def main():
    try:
        data = json.load(sys.stdin)
    except Exception as e:
        return block("вход хука не разобран (%s)" % e.__class__.__name__, "")
    if not isinstance(data, dict) or data.get("tool_name") != "Bash":
        return 0
    cmd = (data.get("tool_input") or {}).get("command") or ""
    try:
        cfg = json.load(open(RULES_FILE, encoding="utf-8"))
        rules = cfg["rules"]
        for r in rules:
            for p in r.get("all", []) + r.get("none", []):
                re.compile(p)
        allow_ok = cfg.get("allow_owner_ok", True) is not False
    except Exception as e:
        return block("правила %s не читаются (%s: %s), почините файл"
                     % (RULES_FILE, e.__class__.__name__, str(e)[:120]), cmd)
    # Чтение одной командой (grep по исходникам) - не действие.
    if re.match(r"\s*(grep|rg|cat|less|head|tail|wc|sed\s+-n)\b", cmd) and not re.search(r"[|;&<>`$]", cmd):
        return 0
    for rule in rules:
        if not matches(rule, cmd):
            continue
        why = rule.get("why", "запрещённая команда")
        ok = re.search(r"#\s*owner-ok:\s*(\S.*)", cmd) if allow_ok else None
        if ok:
            log("OWNER-OK [%s] %s :: %s" % (why, ok.group(1)[:200], cmd[:300].replace("\n", " ")))
            return 0
        hint = ("Нужно разрешение человека на это конкретное действие; после него добавить в команду "
                "«# owner-ok: <что разрешено>»." if allow_ok
                else "Пометки owner-ok выключены (allow_owner_ok: false): команду запускает человек.")
        return block("%s. %s" % (why, hint), cmd)
    return 0


if __name__ == "__main__":
    sys.exit(main())
