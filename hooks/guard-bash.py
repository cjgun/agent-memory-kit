#!/usr/bin/env python3
# Хук PreToolUse для Bash: блокирует команды, которые вы запретили агенту.
# Правила - в guard-rules.json рядом (регулярные выражения).
#
# Это предохранитель от случайной опасной команды, а НЕ контроль доступа:
# - хук видит только текст команды: вызов изнутри скрипта, другой инструмент
#   (Write, Edit) или хитро собранная строка мимо него пройдут;
# - пометку «# owner-ok: <что разрешено>» агент технически может поставить сам.
#   Она пишется в журнал, а правило «ставить только после слова
#   человека» держится на инструкции агенту. Не нужна - "allow_owner_ok": false
#   в guard-rules.json.
# Настоящий запрет - права в системе: отдельный пользователь, нет ключей, нет доступа.
#
# Журнал - ~/.cache/agent-memory-kit/guard-bash.log (права 600; другой путь - GUARD_LOG).
# В нём текст заблокированных и разрешённых пометкой команд, до 300 знаков: пароль,
# написанный прямо в команде, окажется в журнале. Поэтому журнал лежит не рядом с хуком:
# при установке в проект он попадал бы в дерево проекта и в его git.
#
# Поля правила, кроме all и none:
#   "per_command": true - шаблоны должны совпасть в одной простой команде (строка режется
#       по ; && || | & ( ) ` $( и переводам строки), а не где угодно в строке: иначе
#       «rm -rf dist && git push origin main» выглядит как принудительный push;
#   "also_reads": true  - правило действует и на команду-чтение (см. READ ниже); нужно
#       для запретов на чтение: файлы секретов, ключи.
#
# Ошибка чтения правил (в том числе неверный тип поля), неверный вход или сбой самого
# хука - команда блокируется кодом 2 (лучше остановиться, чем молча пропустить всё).
import datetime
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
RULES_FILE = os.path.join(HERE, "guard-rules.json")
LOG = os.environ.get("GUARD_LOG") or os.path.expanduser("~/.cache/agent-memory-kit/guard-bash.log")
SEG = re.compile(r"\|\||&&|[;|&\n()`]|\$\(")       # границы простых команд (кавычки не разбираются)


def log(line):
    try:
        os.makedirs(os.path.dirname(LOG), mode=0o700, exist_ok=True)
        fd = os.open(LOG, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
        with os.fdopen(fd, "a", encoding="utf-8") as f:
            f.write(datetime.datetime.now().strftime("%F %T ") + line + "\n")
    except OSError:
        pass


def block(why, cmd):
    log("BLOCK [%s] %s" % (why[:200], cmd[:300].replace("\n", " ")))
    print("Заблокировано хуком guard-bash: %s" % why, file=sys.stderr)
    return 2


def matches(rule, cmd):
    """Все шаблоны all - есть в команде, ни одного из none - нет.
    per_command - то же, но внутри одной простой команды из строки."""
    def one(text):
        if not all(re.search(p, text, re.I) for p in rule.get("all", [])):
            return False
        return not any(re.search(p, text, re.I) for p in rule.get("none", []))
    if rule.get("per_command"):
        return any(one(seg) for seg in SEG.split(cmd))
    return one(cmd)


def load_rules():
    """Правила с проверкой типов: любое отклонение - исключение (и блок), а не тихий пропуск."""
    cfg = json.load(open(RULES_FILE, encoding="utf-8"))
    if not isinstance(cfg, dict) or not isinstance(cfg.get("rules"), list):
        raise ValueError("нужен объект с полем rules - списком")
    allow = cfg.get("allow_owner_ok", True)
    if not isinstance(allow, bool):
        raise ValueError("allow_owner_ok - только true или false")
    for i, r in enumerate(cfg["rules"]):
        if not isinstance(r, dict):
            raise ValueError("правило %d - не объект" % i)
        if not isinstance(r.get("why", ""), str):
            raise ValueError("правило %d: why - не строка" % i)
        for k in ("all", "none"):
            v = r.get(k, [])
            if not isinstance(v, list) or not all(isinstance(p, str) and p for p in v):
                raise ValueError("правило %d: %s - не список непустых строк" % (i, k))
            for p in v:
                re.compile(p)
        for k in ("per_command", "also_reads"):
            if not isinstance(r.get(k, False), bool):
                raise ValueError("правило %d: %s - только true или false" % (i, k))
        if not r.get("all"):
            raise ValueError("правило %d: пустой all (сработало бы на любую команду или ни на одну)" % i)
    return cfg["rules"], allow


def main():
    try:
        data = json.load(sys.stdin)
    except Exception as e:
        return block("вход хука не разобран (%s)" % e.__class__.__name__, "")
    if not isinstance(data, dict):
        return block("вход хука - не объект", "")
    if data.get("tool_name") != "Bash":
        return 0
    ti = data.get("tool_input")
    cmd = ti.get("command") if isinstance(ti, dict) else None
    if not isinstance(cmd, str):
        return block("в входе хука нет текста команды (tool_input.command)", "")
    try:
        rules, allow_ok = load_rules()
    except Exception as e:
        return block("правила %s не читаются (%s: %s), почините файл"
                     % (RULES_FILE, e.__class__.__name__, str(e)[:120]), cmd)
    # Чтение одной командой (grep по исходникам) - не действие. sed и rg сюда не входят:
    # у sed есть команды e (выполнить) и w (записать), rg --pre запускает программу.
    # Такую команду проверяют только правила с "also_reads": true (запреты на чтение).
    read = bool(re.match(r"\s*(grep|cat|head|tail|wc)\s", cmd) and not re.search(r"[|;&<>`$\n\\]", cmd))
    for rule in rules:
        if read and not rule.get("also_reads"):
            continue
        if not matches(rule, cmd):
            continue
        why = rule.get("why") or "запрещённая команда"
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
    # Любой непойманный сбой - тоже блок (код 2): код 1 Claude Code считает
    # неблокирующей ошибкой и выполнил бы команду.
    try:
        rc = main()
    except BaseException as e:
        if isinstance(e, SystemExit) and e.code in (0, 2):
            raise
        rc = block("сбой хука (%s)" % e.__class__.__name__, "")
    sys.exit(rc)
