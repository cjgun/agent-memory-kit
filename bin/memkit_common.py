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
    base = os.path.expanduser("~/.claude/projects")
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
        m = os.path.join(base, slug(d), "memory")
        if not os.path.isfile(os.path.join(m, "MEMORY.md")):
            continue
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
    sys.exit("%s: нет памяти для %s - запустите из каталога проекта, задайте MEM_DIR "
             "или поставьте память: install.sh --project <каталог>%s" % (me, os.getcwd(), slug_rule_hint()))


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


def compat_report():
    """Печатает версию Claude Code и итог сверки правила имён. Код 1 - правило не сходится."""
    v = cc_version()
    if v is None:
        print("Claude Code: не найден в PATH (версию не сверить)")
    elif v in TESTED:
        print("Claude Code %s: набор на этой версии проверен" % v)
    else:
        print("Claude Code %s: набор проверен на %s. Каталог памяти, слаг и хуки - внутренности "
              "Claude Code, после обновления сверьте: memory-find --selftest и одна живая сессия"
              % (v, ", ".join(TESTED)))
    same, diff = slug_rule_check()
    if not same and not diff:
        print("каталоги проектов: сессий Claude Code ещё нет, сверять не с чем")
        return 0
    print("каталоги проектов: по правилу набора названо %d, иначе - %d" % (same, len(diff)))
    for name, cwd, want in diff[:5]:
        print("  %s -> каталог %s, набор ждёт %s" % (cwd, name, want))
    if diff and not same:
        print("ПРАВИЛО ИМЁН НЕ СХОДИТСЯ: команды набора не найдут память. Сообщите версию "
              "Claude Code автору набора.")
        return 1
    if diff:
        print("  (единичные расхождения - сессии, начатые в одном каталоге и продолженные в другом)")
    return 0


if __name__ == "__main__":
    sys.exit(compat_report())
