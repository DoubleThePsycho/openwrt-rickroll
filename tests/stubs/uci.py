#!/usr/bin/env python3
"""Minimal stand-in for OpenWrt's `uci`, backed by plain files. TEST USE ONLY.

Committed config lives in $UCI_ROOT/etc/config/<name> (real UCI file format).
Staged (uncommitted) config lives in $UCI_ROOT/tmp/.uci/<name>, plus a
<name>.dirty marker. Like the real tool, a config counts as "changed" after
any mutation that alters state, even if the end result equals the committed
state (e.g. delete + recreate), because real uci tracks a delta list.

Supported: get set add add_list del_list delete show export changes commit revert.
UCI_COMMITTED_ONLY=1 makes every read ignore staged changes (a consumer that, unlike
the real netifd, does not see them).
Known simplifications: add_list ignores duplicates; `changes` prints a single
marker line per config instead of the real delta syntax.
"""
import os
import re
import shlex
import sys

ROOT = os.environ["UCI_ROOT"]
CONF = os.path.join(ROOT, "etc", "config")
STAGE = os.path.join(ROOT, "tmp", ".uci")
QUIET = False


class Sec:
    def __init__(self, name, typ, anon=False):
        self.name, self.type, self.anon, self.opts = name, typ, anon, {}


def die(msg, code=1):
    if not QUIET:
        sys.stderr.write("uci: %s\n" % msg)
    sys.exit(code)


def parse(path):
    secs = []
    with open(path, encoding="utf-8") as fh:
        for raw in fh:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            t = shlex.split(line)
            if t[0] == "config":
                if len(t) > 2:
                    secs.append(Sec(t[2], t[1]))
                else:
                    secs.append(Sec("cfg%06x" % (len(secs) + 1), t[1], True))
            elif t[0] == "option":
                secs[-1].opts[t[1]] = t[2]
            elif t[0] == "list":
                cur = secs[-1].opts.get(t[1])
                if not isinstance(cur, list):
                    cur = []
                    secs[-1].opts[t[1]] = cur
                cur.append(t[2])
    return secs


def q(v):
    return "'" + v.replace("'", "'\\''") + "'"


def dump(pkg, secs):
    out = ["package %s\n" % pkg]
    for s in secs:
        out.append("config %s%s" % (s.type, "" if s.anon else " " + q(s.name)))
        for k, v in s.opts.items():
            if isinstance(v, list):
                for i in v:
                    out.append("\tlist %s %s" % (k, q(i)))
            else:
                out.append("\toption %s %s" % (k, q(v)))
        out.append("")
    return "\n".join(out) + "\n"


def staged_path(c):
    return os.path.join(STAGE, c)


def load(c):
    p = staged_path(c)
    if not os.path.exists(p) or os.environ.get("UCI_COMMITTED_ONLY") == "1":
        p = os.path.join(CONF, c)
    if not os.path.exists(p):
        return None
    return parse(p)


def need(c):
    secs = load(c)
    if secs is None:
        die("Entry not found")
    return secs


def save(c, secs):
    os.makedirs(STAGE, exist_ok=True)
    with open(staged_path(c), "w", encoding="utf-8", newline="\n") as fh:
        fh.write(dump(c, secs))
    open(staged_path(c) + ".dirty", "w").close()


def find(secs, name):
    m = re.match(r"^@([^\[]+)\[(-?\d+)\]$", name)
    if m:
        lst = [s for s in secs if s.type == m.group(1)]
        try:
            return lst[int(m.group(2))]
        except IndexError:
            return None
    for s in secs:
        if s.name == name:
            return s
    return None


def split_ref(ref):
    m = re.match(r"^([^.]+)\.(@[^\[.]+\[-?\d+\]|[^.@]+)(?:\.([^.]+))?$", ref)
    if not m:
        die("Parse error")
    return m.group(1), m.group(2), m.group(3)


def show_name(secs, s):
    if not s.anon:
        return s.name
    same = [x for x in secs if x.type == s.type]
    return "@%s[%d]" % (s.type, same.index(s))


def main(argv):
    global QUIET
    # Never emit CRLF, even on Windows: the scripts under test expect Unix output.
    sys.stdout.reconfigure(newline="\n")
    args = []
    for a in argv:
        if a == "-q":
            QUIET = True
        else:
            args.append(a)
    if not args:
        die("Usage error", 255)

    with open(os.path.join(ROOT, "uci.trace"), "a") as tr:
        tr.write(" ".join(args) + "\n")

    cmd, rest = args[0], args[1:]

    if cmd == "get":
        c, s, o = split_ref(rest[0])
        sec = find(need(c), s)
        if sec is None:
            die("Entry not found")
        if o is None:
            print(sec.type)
        else:
            v = sec.opts.get(o)
            if v is None:
                die("Entry not found")
            print(" ".join(v) if isinstance(v, list) else v)

    elif cmd == "set":
        ref, _, val = rest[0].partition("=")
        c, s, o = split_ref(ref)
        secs = need(c)
        sec = find(secs, s)
        changed = False
        if o is None:
            if sec is None:
                secs.append(Sec(s, val))
                changed = True
            elif sec.type != val:
                sec.type = val
                changed = True
        else:
            if sec is None:
                die("Entry not found")
            if sec.opts.get(o) != val:
                sec.opts[o] = val
                changed = True
        if changed:
            save(c, secs)

    elif cmd == "add_list":
        ref, _, val = rest[0].partition("=")
        c, s, o = split_ref(ref)
        secs = need(c)
        sec = find(secs, s)
        if sec is None or o is None:
            die("Entry not found")
        cur = sec.opts.get(o)
        if cur is None:
            cur = []
        elif not isinstance(cur, list):
            cur = [cur]
        if val not in cur:
            cur.append(val)
            sec.opts[o] = cur
            save(c, secs)

    elif cmd == "del_list":
        ref, _, val = rest[0].partition("=")
        c, s, o = split_ref(ref)
        secs = need(c)
        sec = find(secs, s)
        if sec is None or o is None:
            die("Entry not found")
        cur = sec.opts.get(o)
        if isinstance(cur, list) and val in cur:
            cur.remove(val)
            if cur:
                sec.opts[o] = cur
            else:
                del sec.opts[o]
            save(c, secs)

    elif cmd == "delete":
        c, s, o = split_ref(rest[0])
        secs = need(c)
        sec = find(secs, s)
        if sec is None:
            die("Entry not found")
        if o is None:
            secs.remove(sec)
        else:
            if o not in sec.opts:
                die("Entry not found")
            del sec.opts[o]
        save(c, secs)

    elif cmd == "add":
        c, typ = rest[0], rest[1]
        secs = need(c)
        name = "cfg%06x" % (len(secs) + 1)
        secs.append(Sec(name, typ, anon=True))
        save(c, secs)
        print(name)

    elif cmd == "show":
        c = rest[0]
        secs = need(c)
        for s in secs:
            n = show_name(secs, s)
            print("%s.%s=%s" % (c, n, s.type))
            for k, v in s.opts.items():
                vals = v if isinstance(v, list) else [v]
                print("%s.%s.%s=%s" % (c, n, k, " ".join(q(x) for x in vals)))

    elif cmd == "export":
        sys.stdout.write(dump(rest[0], need(rest[0])))

    elif cmd == "changes":
        names = rest or [f[:-6] for f in sorted(os.listdir(STAGE)) if f.endswith(".dirty")] if os.path.isdir(STAGE) else rest
        for c in names:
            if os.path.exists(staged_path(c) + ".dirty"):
                print("%s.changed" % c)

    elif cmd == "revert":
        # revert CONFIG | CONFIG.SECTION | CONFIG.SECTION.OPTION : drop staged changes there.
        ref = rest[0]
        if "." not in ref:
            c = ref
            for f in (staged_path(c), staged_path(c) + ".dirty"):
                if os.path.exists(f):
                    os.remove(f)
        else:
            import copy
            c, sname, o = split_ref(ref)
            cpath = os.path.join(CONF, c)
            committed = parse(cpath) if os.path.exists(cpath) else []
            secs = need(c)
            sec, csec = find(secs, sname), find(committed, sname)
            if o is None:
                if sec is not None:
                    secs.remove(sec)
                if csec is not None:
                    secs.append(copy.deepcopy(csec))
            else:
                if sec is None and csec is not None:
                    sec = copy.deepcopy(csec)
                    secs.append(sec)
                if sec is not None:
                    if csec is not None and o in csec.opts:
                        sec.opts[o] = copy.deepcopy(csec.opts[o])
                    else:
                        sec.opts.pop(o, None)
            if dump(c, secs) == dump(c, committed):
                for f in (staged_path(c), staged_path(c) + ".dirty"):
                    if os.path.exists(f):
                        os.remove(f)
            else:
                save(c, secs)

    elif cmd == "commit":
        names = rest or ([f[:-6] for f in sorted(os.listdir(STAGE)) if f.endswith(".dirty")] if os.path.isdir(STAGE) else [])
        for c in names:
            sp = staged_path(c)
            if os.path.exists(sp):
                with open(sp, encoding="utf-8") as src, open(os.path.join(CONF, c), "w", encoding="utf-8", newline="\n") as dst:
                    dst.write(src.read())
                os.remove(sp)
            if os.path.exists(sp + ".dirty"):
                os.remove(sp + ".dirty")

    else:
        die("Invalid command: %s" % cmd, 255)


if __name__ == "__main__":
    main(sys.argv[1:])
