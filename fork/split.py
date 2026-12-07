#!/usr/bin/env python3
"""Splits this fork into modules, each one a Pull Request for official MiaUI.

A module is a list of files it owns (fork/modules.json) plus marked blocks in
files it shares with others. Markers are comment lines (// in C, # in shell
and makefiles, <!-- --> in Markdown):

    // [mod wifi]            the lines up to [else] or [end]: only with wifi
    // [mod usbhost|hdmi]    ...with either of them
    // [mod !wifi]           ...without it
    // [else]                the other case: the original code, each line
    //~    return 0;         commented out with //~ (#~ in shell)
    // [end]

Blocks nest. Every change the fork makes to a file it doesn't own must be in
a block, so that with no module the file comes out as the official one:
`check` verifies that.

    fork/split.py list
    fork/split.py check [--base REF]
    fork/split.py export MODULE... --out DIR [--base REF]
    fork/split.py branch MODULE... --name BRANCH [--base REF] [--dir DIR]

export writes the files of the base (the official main) with only the chosen
modules (and what they need) into DIR, a checkout of the base. branch makes
that checkout: a git worktree on a new branch, with the result staged, ready
to commit and push for a PR.
"""
import argparse, json, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
MODULES = os.path.join(HERE, "modules.json")

STYLES = { # comment style by file: (start, end) of a marker line, and the prefix of a commented-out line
    "c": ("//", "", "//~"),
    "sh": ("#", "", "#~"),
    "md": ("<!--", "-->", "<!--~"),
}


def style_of(path):
    name = os.path.basename(path)
    ext = os.path.splitext(name)[1]
    if ext in (".c", ".h"): return STYLES["c"]
    if ext == ".md": return STYLES["md"]
    return STYLES["sh"] # scripts, init scripts, makefiles, .gitignore


def git(*args, check=True):
    r = subprocess.run(["git", "-C", REPO] + list(args), capture_output=True)
    if check and r.returncode:
        sys.exit("git %s: %s" % (" ".join(args), r.stderr.decode().strip()))
    return r


def load():
    with open(MODULES) as f:
        spec = json.load(f)
    mods = spec["modules"]
    for name, m in mods.items():
        for d in m.get("deps", []):
            if d not in mods: sys.exit("%s: unknown dependency %s" % (name, d))
    return spec, mods


def closure(mods, names):
    out = set()
    todo = list(names)
    while todo:
        n = todo.pop()
        if n not in mods: sys.exit("unknown module: %s (fork/split.py list)" % n)
        if n in out: continue
        out.add(n)
        todo += mods[n].get("deps", [])
    return out


class MarkerError(Exception):
    pass


def cond_true(cond, enabled):
    cond = cond.strip()
    if cond.startswith("!"): return not cond_true(cond[1:], enabled)
    return any(c.strip() in enabled for c in cond.split("|"))


def process(text, path, enabled):
    """The file with the blocks of the enabled modules, without markers."""
    start, end, off = style_of(path)
    mark = re.compile(r"^\s*" + re.escape(start) + r"\s*\[(mod\s+[^\]]+|else|end)\]\s*" + re.escape(end) + r"\s*$")
    out = []
    stack = [] # (parent visible, condition, in else)
    lines = text.split("\n")
    for n, line in enumerate(lines, 1):
        m = mark.match(line)
        visible = all(f[0] for f in stack)
        if m:
            word = m.group(1)
            if word.startswith("mod"):
                c = cond_true(word[3:], enabled)
                stack.append([visible and c, c, False])
            elif word == "else":
                if not stack or stack[-1][2]: raise MarkerError("%s:%d: [else] without [mod]" % (path, n))
                f = stack[-1]
                parent = all(x[0] for x in stack[:-1])
                f[0], f[2] = parent and not f[1], True
            else:
                if not stack: raise MarkerError("%s:%d: [end] without [mod]" % (path, n))
                stack.pop()
            continue
        in_else = any(f[2] for f in stack)
        if stack and stack[-1][2]:
            if not line.startswith(off): raise MarkerError("%s:%d: a line in [else] must start with %s" % (path, n, off))
            if visible:
                body = line[len(off):]
                if end and body.endswith(end): body = body[:-len(end)]
                out.append(body)
            continue
        if visible: out.append(line)
    if stack: raise MarkerError("%s: [mod] not closed" % path)
    return "\n".join(out)


def changed_files(base):
    """What the working tree changes from base, uncommitted and new files included."""
    r = git("diff", "--name-status", "--no-renames", base)
    files = []
    for l in r.stdout.decode().splitlines():
        st, p = l.split("\t", 1)
        files.append((st, p))
    for p in git("ls-files", "--others", "--exclude-standard").stdout.decode().splitlines():
        files.append(("A", p))
    return files


def owner_map(mods):
    own = {}
    for name, m in mods.items():
        for p in m.get("files", []):
            if p in own: sys.exit("%s owned by %s and %s" % (p, own[p], name))
            own[p] = name
    return own


def base_bytes(base, path):
    r = git("show", "%s:%s" % (base, path), check=False)
    return r.stdout if r.returncode == 0 else None


def head_bytes(path):
    with open(os.path.join(REPO, path), "rb") as f:
        return f.read()


def is_text(data):
    return b"\0" not in data[:8192]


def result(path, own, enabled, base):
    """The bytes of path with these modules; None: the file isn't there."""
    o = own.get(path)
    if o is not None and o not in enabled:
        return base_bytes(base, path)
    if not os.path.exists(os.path.join(REPO, path)):
        return None
    data = head_bytes(path)
    if not is_text(data): return data
    return process(data.decode("utf-8"), path, enabled).encode("utf-8")


def cmd_list(args):
    spec, mods = load()
    for name, m in mods.items():
        deps = ", ".join(m.get("deps", [])) or "-"
        tag = " (fork only: never for a PR)" if m.get("fork_only") else ""
        print("%-10s needs %-18s %s%s" % (name, deps, m.get("title", ""), tag))


def cmd_check(args):
    spec, mods = load()
    own = owner_map(mods)
    ok = True
    files = changed_files(args.base)
    names = {p for _, p in files}
    for p in own:
        if p not in names and not os.path.exists(os.path.join(REPO, p)):
            print("modules.json: %s is not in the tree" % p); ok = False
    for st, p in files:
        if st == "D":
            if p not in own: print("%s: deleted, and no module owns it" % p); ok = False
            continue
        try:
            none = result(p, own, set(), args.base)
            alls = result(p, own, set(mods), args.base)
        except MarkerError as e:
            print(e); ok = False; continue
        if p not in own and none != base_bytes(args.base, p):
            print("%s: with no module it isn't the official file: a change outside the [mod] blocks" % p); ok = False
        fork_file = p in own and mods[own[p]].get("fork_only")
        if not fork_file and alls is not None and is_text(alls) and re.search(rb"\[(mod [^\]]+|else|end)\]", alls):
            print("%s: a marker left after processing" % p); ok = False
    print("check: %s (%d files changed from %s)" % ("ok" if ok else "FAILED", len(files), args.base))
    return 0 if ok else 1


def export(mods_wanted, out, base):
    spec, mods = load()
    enabled = closure(mods, mods_wanted)
    fork = [n for n in enabled if mods[n].get("fork_only")]
    if fork: print("note: %s is fork-only (not for a PR)" % ", ".join(fork))
    own = owner_map(mods)
    n = 0
    for st, p in changed_files(base):
        data = result(p, own, enabled, base)
        dst = os.path.join(out, p)
        if data is None:
            if os.path.lexists(dst): os.remove(dst); n += 1
            continue
        os.makedirs(os.path.dirname(dst) or ".", exist_ok=True)
        old = open(dst, "rb").read() if os.path.exists(dst) else None
        if old != data:
            with open(dst, "wb") as f: f.write(data)
            # scripts keep their mode
            src = os.path.join(REPO, p)
            if os.path.exists(src): os.chmod(dst, os.stat(src).st_mode & 0o777)
            n += 1
    print("%s: %s (%d files written)" % (out, ", ".join(sorted(enabled)), n))
    return enabled


def cmd_export(args):
    export(args.modules, args.out, args.base)


def cmd_branch(args):
    d = args.dir or os.path.join(os.path.dirname(REPO), args.name.replace("/", "-"))
    if os.path.exists(d): sys.exit("%s already exists" % d)
    git("worktree", "add", "-b", args.name, d, args.base)
    enabled = export(args.modules, d, args.base)
    subprocess.run(["git", "-C", d, "add", "-A"], check=True)
    print("\nbranch %s in %s, staged. Next:" % (args.name, d))
    print("  cd %s && git diff --cached --stat" % d)
    print("  git commit -m '...' && git push -u origin %s" % args.name)


def main():
    ap = argparse.ArgumentParser(description="Split the fork into modules (one PR each).")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("list")
    c = sub.add_parser("check"); c.add_argument("--base", default="origin/main")
    e = sub.add_parser("export"); e.add_argument("modules", nargs="+"); e.add_argument("--out", required=True); e.add_argument("--base", default="origin/main")
    b = sub.add_parser("branch"); b.add_argument("modules", nargs="+"); b.add_argument("--name", required=True)
    b.add_argument("--base", default="origin/main"); b.add_argument("--dir")
    a = ap.parse_args()
    return {"list": cmd_list, "check": cmd_check, "export": cmd_export, "branch": cmd_branch}[a.cmd](a) or 0


if __name__ == "__main__":
    sys.exit(main())
