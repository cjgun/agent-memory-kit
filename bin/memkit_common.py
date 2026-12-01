#!/usr/bin/env python3
"""memkit_common - общее для команд agent-memory-kit: где Claude Code держит память проекта.

Лежит рядом с командами (~/.local/bin) и подключается ими как модуль. Запуск файлом -
то же, что `memory-lint --compat`: версия Claude Code и проверка правила имён каталогов.
"""
import json
import os
import sys

# версии Claude Code, на которых правила ниже (слаг, корень git, каталог памяти) сверены живьём
TESTED = ("2.1.332", "2.1.333")


def slug(path):
    """Имя каталога проекта в ~/.claude/projects - как у Claude Code (проверено на 2.1.332):
    каждая единица UTF-16, кроме латинских букв и цифр, - дефис; длиннее 200 - обрезка
    и хеш пути (как String.hashCode в JS), в base36."""
    u = path.encode("utf-16-le")
    codes = [int.from_bytes(u[i:i + 2], "little") for i in range(0, len(u), 2)]
    s = "".join(chr(c) if c < 128 and chr(c).isalnum() else "-" for c in codes)
    if len(s) <= 200:
        return s
    h = 0
    for c in codes:
        h = (h * 31 + c) & 0xFFFFFFFF
    h = abs(h - (1 << 32) if h >= 1 << 31 else h)
    d, b36 = "0123456789abcdefghijklmnopqrstuvwxyz", ""
    while True:
        h, r = divmod(h, 36)
        b36 = d[r] + b36
        if not h:
            break
    return s[:200] + "-" + b36


def git_root(d):
    """Корень git для каталога - как его берёт Claude Code под память (проверено на 2.1.332):
    у подкаталога - корень репозитория, у worktree - основной репозиторий. Не git - None."""
    try:
        import subprocess
        r = subprocess.run(["git", "-C", d, "rev-parse", "--show-toplevel", "--git-common-dir"],
                           capture_output=True, text=True, timeout=3)
        if r.returncode != 0:
            return None
        top, common = r.stdout.splitlines()[:2]
    except Exception:
        return None
    common = os.path.realpath(os.path.join(d, common))
    if os.path.basename(common) == ".git":
        return os.path.dirname(common)
    return os.path.realpath(top)


def config_dir():
    """Каталог настроек Claude Code: CLAUDE_CONFIG_DIR, если задан, иначе ~/.claude (документировано)."""
    return os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")


def projects_base():
    """Где Claude Code держит каталоги проектов (журналы сессий и память)."""
    return os.path.join(config_dir(), "projects")


def project_dir_name(path):
    """Имя каталога проекта: CLAUDE_CODE_PROJECT_DIR_NAME, если задан (документировано, 2.1.234+),
    иначе правило слага. Правило слага в документации описано для журналов сессий и для памяти
    отдельно не названо - поэтому явная настройка старше его."""
    name = os.environ.get("CLAUDE_CODE_PROJECT_DIR_NAME")
    # по документации переменная действует только вместе с CLAUDE_CONFIG_DIR, иначе игнорируется
    return name if name and os.environ.get("CLAUDE_CONFIG_DIR") else slug(path)


def settings_files(project=None):
    """Файлы настроек Claude Code, где может стоять autoMemoryDirectory, в порядке старшинства.

    Порядок как у самого Claude Code: policy, затем local проекта, project, user. Значение из
    project/local Claude Code принимает под тем же правилом доверия к рабочему каталогу, что хуки.
    """
    out = [("policy", "/etc/claude-code/managed-settings.json")]
    if project:
        out += [("local", os.path.join(project, ".claude", "settings.local.json")),
                ("project", os.path.join(project, ".claude", "settings.json"))]
    out.append(("user", os.path.join(config_dir(), "settings.json")))   # CLAUDE_CONFIG_DIR переносит и настройки
    return out


def setting(key, project=None):
    """Значение ключа из первого файла настроек, где он задан.

    Возвращает (значение, область, файл) или (None, None, None). Битый JSON не роняет команду:
    файл пропускается, а memory-lint --compat о нём скажет отдельно.
    """
    for scope, path in settings_files(project):
        try:
            with open(path, encoding="utf-8") as f:
                data = json.load(f)
        except (OSError, ValueError):
            continue
        if isinstance(data, dict) and key in data:
            return data[key], scope, path
    return None, None, None


def auto_memory_dir(project=None):
    """Каталог памяти из документированной настройки autoMemoryDirectory.

    Возвращает (путь или None, область, файл, причина отказа). Путь обязан быть абсолютным или
    начинаться с ~/ - иначе Claude Code такое значение не примет, и набор тоже не берёт.
    """
    val, scope, path = setting("autoMemoryDirectory", project)
    if val is None:
        return None, None, None, None
    if not isinstance(val, str) or not val.strip():
        return None, scope, path, "значение не строка"
    v = val.strip()
    if not (v.startswith("/") or v.startswith("~/")):
        return None, scope, path, "путь не абсолютный и не начинается с ~/ (Claude Code такое не примет)"
    return os.path.expanduser(v), scope, path, None


def memory_dir_plan(project):
    """Куда набор будет ставить и где будет искать память этого проекта.

    Возвращает словарь: dir, source ("MEM_DIR" | "autoMemoryDirectory" | "слаг"), scope, file, note.
    Старшинство: MEM_DIR (явно у команды), затем autoMemoryDirectory, затем правило имени каталога.
    """
    env = os.environ.get("MEM_DIR")
    if env:
        return {"dir": env, "source": "MEM_DIR", "scope": None, "file": None, "note": None}
    explicit, scope, path, why = auto_memory_dir(project)
    if explicit:
        return {"dir": explicit, "source": "autoMemoryDirectory", "scope": scope, "file": path,
                "note": None}
    return {"dir": os.path.join(projects_base(), project_dir_name(project), "memory"),
            "source": "слаг", "scope": None, "file": None,
            "note": ("autoMemoryDirectory=%s в %s не взят: %s" % (path, scope, why)) if why else None}


def mem_dir(start=None, quiet=False):
    """Каталог памяти текущего проекта.

    MEM_DIR из окружения - если задан явно (нет там MEMORY.md - отказ, а не пустой ответ).
    Иначе память Claude Code ~/.claude/projects/<слаг>/memory для первого из: start,
    CLAUDE_PROJECT_DIR, текущий каталог - у которого есть MEMORY.md. Для каталога внутри
    git сначала берётся корень репозитория (у worktree - основной репозиторий): так память
    держит сам Claude Code; потом сам каталог (установки прошлых версий).
    Общего каталога «на все проекты» нет: память одного проекта не попадает в другой.
    Слаг (всё, кроме букв и цифр, - дефис) у project-alpha и project_alpha один и тот же:
    install.sh пишет в память файл .project-path с каталогом проекта, и память
    с чужим .project-path не берётся.
    """
    me = os.path.basename(sys.argv[0])
    env = os.environ.get("MEM_DIR")
    if env:
        if os.path.isfile(os.path.join(env, "MEMORY.md")):
            return env
        if quiet:
            return None
        sys.exit("%s: MEM_DIR=%s - там нет MEMORY.md (неверный путь?)" % (me, env))
    cands = []
    for d in (start, os.environ.get("CLAUDE_PROJECT_DIR"), os.getcwd()):
        if not d:
            continue
        d = os.path.realpath(d)        # Claude Code берёт реальный путь (ссылка - по цели)
        for x in (git_root(d), d):
            if x and x not in cands:
                cands.append(x)
    other = None
    for d in cands:
        plan = memory_dir_plan(d)
        m = plan["dir"]
        if not os.path.isfile(os.path.join(m, "MEMORY.md")):
            continue
        # Явно заданный каталог (autoMemoryDirectory) может быть общим для нескольких проектов -
        # это осознанный выбор человека, и правило «один слаг - один проект» к нему не применяется.
        if plan["source"] == "autoMemoryDirectory":
            return m
        try:
            owner = open(os.path.join(m, ".project-path"), encoding="utf-8").read().strip()
        except OSError:
            owner = ""
        if owner and owner != d:
            other = other or (d, owner)
            continue
        return m
    if quiet:
        return None
    if other:
        sys.exit("%s: память для %s занята проектом %s (Claude Code сводит оба пути к одному "
                 "слагу) - переименуйте каталог или задайте MEM_DIR" % ((me,) + other))
    plan = memory_dir_plan(cands[0] if cands else os.getcwd())
    extra = ""
    if plan["source"] == "autoMemoryDirectory":
        extra = ("\nautoMemoryDirectory=%s задан (%s: %s), но MEMORY.md там нет - Claude Code "
                 "тоже не найдёт памяти." % (plan["dir"], plan["scope"], plan["file"]))
    elif plan["note"]:
        extra = "\n" + plan["note"]
    sys.exit("%s: нет памяти для %s - запустите из каталога проекта, задайте MEM_DIR "
             "или поставьте память: install.sh --project <каталог>%s%s"
             % (me, os.getcwd(), extra, slug_rule_hint()))


def cc_version():
    """Версия установленного Claude Code («2.1.333») или None."""
    import shutil
    import subprocess
    exe = shutil.which("claude") or os.path.expanduser("~/.local/bin/claude")
    if not os.path.exists(exe):
        return None
    try:
        out = subprocess.run([exe, "--version"], capture_output=True, text=True, timeout=10).stdout
    except Exception:
        return None
    v = out.split()[0] if out.split() else ""
    return v if v[:1].isdigit() else None


def slug_rule_check(limit=300):
    """Сверка правила slug() с тем, что Claude Code создал сам.

    В каждом каталоге ~/.claude/projects берётся свежий журнал сессии, из него - каталог,
    где сессия началась (поле cwd первой записи с ним). Имя каталога должно быть slug(cwd).
    Возвращает (совпало, [(имя каталога, cwd, ожидалось), ...]). Нет сессий - (0, []).
    """
    base = os.path.expanduser("~/.claude/projects")
    same, diff = 0, []
    try:
        names = sorted(os.listdir(base))[:limit]
    except OSError:
        return 0, []
    for name in names:
        d = os.path.join(base, name)
        try:
            logs = [os.path.join(d, f) for f in os.listdir(d) if f.endswith(".jsonl")]
        except OSError:
            continue
        if not logs:
            continue
        cwd = None
        try:
            with open(max(logs, key=os.path.getmtime), encoding="utf-8", errors="replace") as f:
                for i, line in enumerate(f):
                    if i > 60:
                        break
                    try:
                        rec = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(rec, dict) and isinstance(rec.get("cwd"), str):
                        cwd = rec["cwd"]
                        break
        except OSError:
            continue
        if not cwd:
            continue
        want = slug(cwd)
        if want == name:
            same += 1
        else:
            diff.append((name, cwd, want))
    return same, diff


def slug_rule_hint():
    """Дополнение к отказу «нет памяти»: если ни один каталог сессий не назван по правилу
    набора, дело не в проекте, а в новой версии Claude Code."""
    try:
        same, diff = slug_rule_check()
    except Exception:
        return ""
    if diff and not same:
        return ("\nПохоже, Claude Code называет каталоги проектов иначе, чем считает набор "
                "(проверен на %s): например, %s лежит в %s, а набор ждёт %s. "
                "Подробности: memory-lint --compat" % ((", ".join(TESTED),) + (diff[0][1], diff[0][0], diff[0][2])))
    return ""


def settings_problems(project=None):
    """Файлы настроек, которые не читаются или не разбираются: [(путь, причина), ...]."""
    bad = []
    for scope, path in settings_files(project):
        if not os.path.exists(path):
            continue
        try:
            with open(path, encoding="utf-8") as f:
                json.load(f)
        except ValueError as e:
            bad.append((path, "не разобран JSON (%s)" % e.__class__.__name__))
        except OSError as e:
            bad.append((path, "не читается (%s)" % e.__class__.__name__))
    return bad


def memory_source_report(project):
    """Печатает, откуда взят каталог памяти, и предупреждения по документированным настройкам.

    Возвращает True, если каталог задан явно (autoMemoryDirectory или MEM_DIR): тогда правило
    имени каталога для этой памяти не важно.
    """
    plan = memory_dir_plan(project)
    print()
    print("каталог памяти для %s:" % project)
    print("  %s" % plan["dir"])
    print("  источник: %s" % {"MEM_DIR": "MEM_DIR из окружения",
                              "autoMemoryDirectory": "настройка autoMemoryDirectory (%s: %s)"
                                                     % (plan["scope"], plan["file"]),
                              "слаг": "правило имени каталога проекта (слаг)"}[plan["source"]])
    if plan["note"]:
        print("  внимание: %s" % plan["note"])
    index = os.path.join(plan["dir"], "MEMORY.md")
    print("  MEMORY.md: %s" % ("на месте" if os.path.isfile(index) else "нет - Claude Code нечего грузить"))

    on, scope, path = setting("autoMemoryEnabled", project)
    if on is False:
        print("  ВНИМАНИЕ: autoMemoryEnabled=false (%s: %s) - Claude Code не читает и не пишет"
              " авто-память; набор будет складывать заметки в файлы, которые никто не загрузит" % (scope, path))

    if plan["source"] == "autoMemoryDirectory" and plan["scope"] in ("project", "local"):
        perm, _, _ = setting("permissions", project)
        block = bool(isinstance(perm, dict) and perm.get("blockReadsOutsideWorkingDirectories"))
        if block:
            print("  ВНИМАНИЕ: каталог выбран настройкой проекта/локальной, а у вас включён"
                  " permissions.blockReadsOutsideWorkingDirectories - такой каталог Claude Code"
                  " не читает и не заполняет; перенесите настройку в ~/.claude/settings.json")
        else:
            print("  (каталог выбран настройкой проекта: Claude Code доверяет ей по тому же правилу,"
                  " что хукам из настроек репозитория)")
    for path, why in settings_problems(project):
        print("  ВНИМАНИЕ: %s %s - настройки оттуда не прочитаны" % (path, why))
    if os.environ.get("CLAUDE_CONFIG_DIR"):
        print("  CLAUDE_CONFIG_DIR=%s: каталоги проектов берутся оттуда" % os.environ["CLAUDE_CONFIG_DIR"])
    if os.environ.get("CLAUDE_CODE_PROJECT_DIR_NAME"):
        print("  CLAUDE_CODE_PROJECT_DIR_NAME=%s: имя каталога проекта задано переменной"
              % os.environ["CLAUDE_CODE_PROJECT_DIR_NAME"])
    return plan["source"] in ("MEM_DIR", "autoMemoryDirectory")


def _compat():
    """Тело сверки: версия, каталог памяти, правило имён. Возвращает код выхода."""
    v = cc_version()
    if v is None:
        print("Claude Code: не найден в PATH (версию не сверить)")
    elif v in TESTED:
        print("Claude Code %s: набор на этой версии проверен" % v)
    else:
        print("Claude Code %s: набор проверен на %s. Каталог памяти, слаг и хуки - внутренности "
              "Claude Code, после обновления сверьте: memory-find --selftest и одна живая сессия"
              % (v, ", ".join(TESTED)))
    explicit = memory_source_report(git_root(os.getcwd()) or os.getcwd())
    print()
    same, diff = slug_rule_check()
    if not same and not diff:
        print("каталоги проектов: сессий Claude Code ещё нет, сверять не с чем")
        return 0
    print("каталоги проектов: по правилу набора названо %d, иначе - %d" % (same, len(diff)))
    for name, cwd, want in diff[:5]:
        print("  %s -> каталог %s, набор ждёт %s" % (cwd, name, want))
    if diff and not same:
        if explicit:
            print("Правило имён не сходится, но каталог памяти задан явно - команды набора его"
                  " используют, память не потеряется. Сообщите версию Claude Code автору набора.")
            return 0
        print("ПРАВИЛО ИМЁН НЕ СХОДИТСЯ: команды набора не найдут память. Задайте"
              " autoMemoryDirectory в ~/.claude/settings.json или MEM_DIR. Сообщите версию "
              "Claude Code автору набора.")
        return 1
    if diff:
        print("  (единичные расхождения - сессии, начатые в одном каталоге и продолженные в другом)")
    return 0


def compat_report():
    """Печатает сверку и напоминает, что здесь по документации, а что по коду.

    Код 1 - правило имён не сходится и каталог не задан настройкой (команды не найдут память)."""
    rc = _compat()
    print()
    print("по документации Claude Code: каталог ~/.claude/projects/<project>/memory, MEMORY.md в начале"
          " сессии (200 строк или 25 КБ), autoMemoryDirectory, CLAUDE_CONFIG_DIR, ~/.claude/rules,"
          " хуки PreCompact/UserPromptSubmit/PreToolUse и \"onFailure\": \"block\" (с 2.1.295).")
    print("по коду Claude Code, может измениться: формат журналов сессий (на нём сверка имён выше и"
          " skills-rotate), поля name/description в паспорте заметки, фоновая консолидация памяти.")
    return rc


if __name__ == "__main__":
    sys.exit(compat_report())
