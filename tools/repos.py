#!/usr/bin/env python3
"""Read landiskfuntime.repos: clone the trees, check them, export nolibc.

    repos.py import --src DIR [--base URL] [--reference DIR]
                    [--no-checkout NAME]... [--checkout NAME]... [NAME=DIR]...
    repos.py pins [--warn] [--commit-only NAME=DIR]... NAME=DIR...
    repos.py nolibc --git DIR --out DIR
    repos.py version NAME

The manifest is vcstool's format, so that `vcs import` can read it too, but
only the subset written there is understood here: a `repositories:` map of
name -> type/url/version, and a `nolibc:` map. No YAML library, because
nothing else in this build needs one.

A version is either a branch or a full 40-character commit. A commit pin is
exact: a tree anywhere else is an error. A branch pin is a moving target, so
a tree that is not at the branch's tip is reported and the build goes on;
that is what `make import` is for.

`import` only ever touches trees under --src. A tree that config.mk points
somewhere else may have somebody's work in it and is not this tool's to move;
`pins` says whether it is on its pin, and that is all.
"""
import argparse
import os
import re
import subprocess
import sys

DEFAULT_BASE = "/workspace/git"
SHA = re.compile(r"^[0-9a-f]{40}$")


# ------------------------------------------------------------------ manifest
def parse(path):
    """{section: {name: {key: value}}} for the two sections understood."""
    sections = {"repositories": {}, "nolibc": {}}
    section = None
    entry = None
    with open(path) as f:
        for lineno, raw in enumerate(f, 1):
            line = raw.split("#", 1)[0].rstrip()
            if not line:
                continue
            indent = len(line) - len(line.lstrip())
            key, sep, value = line.strip().partition(":")
            if not sep:
                sys.exit(f"{path}:{lineno}: not 'key: value'")
            value = value.strip()
            if indent == 0:
                section = key if key in sections else None
                entry = None
                if section == "nolibc":
                    entry = sections["nolibc"]
            elif section == "repositories" and indent == 2:
                entry = sections["repositories"].setdefault(key, {})
            elif section is not None and entry is not None and indent in (2, 4):
                entry[key] = value
            elif section is not None:
                sys.exit(f"{path}:{lineno}: unexpected indentation")
    for name, repo in sections["repositories"].items():
        for k in ("url", "version"):
            if not repo.get(k):
                sys.exit(f"{path}: {name} has no {k}")
    return sections


def url_of(repo, base):
    url = repo["url"]
    if base and url.startswith(DEFAULT_BASE + "/"):
        url = base.rstrip("/") + url[len(DEFAULT_BASE):]
    return url


# ----------------------------------------------------------------------- git
def git(path, *args, check=True, quiet=False):
    r = subprocess.run(("git", "-C", path) + args, text=True,
                       stdout=subprocess.PIPE,
                       stderr=subprocess.DEVNULL if quiet else None)
    if check and r.returncode:
        raise RuntimeError(f"git -C {path} {' '.join(args)} failed")
    return r.stdout.strip() if r.returncode == 0 else None


def resolve(path, version):
    """The commit a version names in the repository at path, or None."""
    for ref in ((version,) if SHA.match(version)
                else (f"refs/remotes/origin/{version}", f"refs/heads/{version}")):
        sha = git(path, "rev-parse", "-q", "--verify", ref + "^{commit}",
                  check=False, quiet=True)
        if sha:
            return sha
    return None


def remote_tip(url, branch):
    out = subprocess.run(("git", "ls-remote", url, f"refs/heads/{branch}"),
                         text=True, stdout=subprocess.PIPE,
                         stderr=subprocess.DEVNULL).stdout.split()
    return out[0] if out else None


def dirty(path):
    """Changes to tracked files. Untracked files are build output."""
    return bool(git(path, "status", "--porcelain", "--untracked-files=no"))


# -------------------------------------------------------------------- import
def cmd_import(m, args):
    os.makedirs(args.src, exist_ok=True)
    used = {}
    for spec in args.trees:
        name, _, path = spec.partition("=")
        used[name] = path
    failed = []
    for name, repo in m["repositories"].items():
        dest = os.path.join(args.src, name)
        if name in used and os.path.normpath(used[name]) != os.path.normpath(dest):
            # config.mk points the build at a tree of its own, or at none:
            # a clone here would be gigabytes nobody builds from.
            why = f"the build uses {used[name]}" if used[name] else "not built"
            print(f"  skip:    {name} ({why})")
            continue
        url = url_of(repo, args.base)
        ver = repo["version"]
        try:
            fresh = not os.path.isdir(os.path.join(dest, ".git"))
            if name in args.no_checkout:
                checkout = False
            elif name in args.checkout or fresh:
                checkout = True
            else:
                # A clone made without a tree stays without one unless asked:
                # checking the kernel out is gigabytes, and a plain
                # `make import` should not do that to an objects-only clone.
                checkout = os.path.exists(os.path.join(dest, ".git", "index"))
            if fresh:
                print(f"  clone:   {name} <- {url}")
                extra = []
                if name == "linux" and args.reference:
                    # --no-local: for a path, git's local-clone shortcut
                    # copies every pack whatever --reference says, which
                    # across filesystems is the whole kernel history.
                    extra = ["--no-local", "--reference", args.reference]
                subprocess.run(["git", "clone", "-q", "--no-checkout", *extra,
                                url, dest], check=True)
            else:
                print(f"  fetch:   {name} <- {url}")
                git(dest, "fetch", "-q", url,
                    "+refs/heads/*:refs/remotes/origin/*")
            sha = resolve(dest, ver)
            if not sha:
                raise RuntimeError(f"{ver} is not in {url}")
            if not checkout:
                # Objects only: enough for git archive, which is all the root
                # needs from the kernel. `make kernel` wants a checkout.
                print(f"           {name} at {sha[:12]}, objects only "
                      f"(LINUX_CHECKOUT=yes for a tree)")
                continue
            has_tree = git(dest, "rev-parse", "-q", "--verify", "HEAD",
                           check=False, quiet=True) and \
                os.path.exists(os.path.join(dest, ".git", "index"))
            if has_tree and dirty(dest):
                raise RuntimeError(f"{dest} has changes; not moving it")
            if SHA.match(ver):
                git(dest, "checkout", "-q", "--detach", sha)
            else:
                git(dest, "checkout", "-q", "-B", ver, sha)
            print(f"           {name} at {sha[:12]} ({ver if not SHA.match(ver) else 'pinned'})")
        except (RuntimeError, subprocess.CalledProcessError) as e:
            print(f"  ERROR:   {name}: {e}")
            failed.append(name)
    if failed:
        sys.exit(f"import failed for: {' '.join(failed)}")


# ---------------------------------------------------------------------- pins
def cmd_pins(m, args):
    repos = m["repositories"]
    errors = []
    warnings = []

    def check(spec, commit_only):
        name, sep, path = spec.partition("=")
        if not sep or name not in repos:
            sys.exit(f"pins: '{spec}' is not <name>=<dir> for a name in the manifest")
        if not path:
            return                      # set empty in config.mk: not built
        ver = repos[name]["version"]
        if not os.path.isdir(path) or git(path, "rev-parse", "--git-dir",
                                          check=False, quiet=True) is None:
            errors.append(f"{name}: no git tree at {path} (make import?)")
            return
        want = resolve(path, ver)
        if SHA.match(ver) and want != ver:
            errors.append(f"{name}: {ver[:12]} is not in {path} (make import?)")
            return
        if commit_only:
            print(f"  pin:     {name:18} {(want or ver)[:12]} present in {path}")
            return
        index = git(path, "rev-parse", "--git-path", "index", check=False, quiet=True)
        if not index or not os.path.exists(os.path.join(path, index)):
            errors.append(f"{name}: {path} has no tree checked out "
                          f"(make import LINUX_CHECKOUT=yes)" if name == "linux"
                          else f"{name}: {path} has no tree checked out")
            return
        head = git(path, "rev-parse", "-q", "--verify", "HEAD",
                   check=False, quiet=True)
        if SHA.match(ver):
            if head != ver:
                errors.append(f"{name}: {path} is at {(head or 'nothing')[:12]}, "
                              f"pinned to {ver[:12]}")
                return
        else:
            tip = remote_tip(url_of(repos[name], args.base), ver) or want
            if head != tip:
                warnings.append(f"{name}: {path} is at {(head or 'nothing')[:12]}, "
                                f"{ver} is at {(tip or '?')[:12]}")
        if dirty(path):
            errors.append(f"{name}: {path} has uncommitted changes")
            return
        print(f"  pin:     {name:18} {head[:12]} {ver if not SHA.match(ver) else ''}")

    for spec in args.trees:
        check(spec, False)
    for spec in args.commit_only:
        check(spec, True)
    for w in warnings:
        print(f"  WARNING: {w}")
    for e in errors:
        print(f"  {'WARNING' if args.warn else 'ERROR'}:   {e}")
    if errors and not args.warn:
        sys.exit("pins: the trees above are not what landiskfuntime.repos "
                 "says; `make import`, or PINS=warn to build anyway")


# -------------------------------------------------------------------- nolibc
def cmd_nolibc(m, args):
    n = m["nolibc"]
    ver, path = n["version"], n["path"]
    stamp = os.path.join(args.out, ".pin")
    if os.path.exists(stamp) and open(stamp).read().strip() == ver:
        return
    if resolve(args.git, ver) != ver:
        sys.exit(f"nolibc: {ver[:12]} is not in {args.git} (make import?)")
    tmp = args.out + ".tmp"
    subprocess.run(["rm", "-rf", tmp], check=True)
    os.makedirs(tmp)
    archive = subprocess.Popen(("git", "-C", args.git, "archive", ver, path),
                               stdout=subprocess.PIPE)
    subprocess.run(("tar", "-x", "-C", tmp, "--strip-components",
                    str(path.rstrip("/").count("/") + 1)),
                   stdin=archive.stdout, check=True)
    if archive.wait():
        sys.exit("nolibc: git archive failed")
    with open(os.path.join(tmp, ".pin"), "w") as f:
        f.write(ver + "\n")
    subprocess.run(["rm", "-rf", args.out], check=True)
    os.rename(tmp, args.out)
    print(f"  nolibc:  {args.out} from {n.get('from', 'linux')} {ver[:12]}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", default="landiskfuntime.repos")
    ap.add_argument("--base", default=None,
                    help=f"replaces {DEFAULT_BASE} at the front of every URL")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("import")
    p.add_argument("--src", required=True)
    p.add_argument("--reference", default=None,
                   help="an existing linux repository to borrow objects from")
    p.add_argument("--no-checkout", action="append", default=[])
    p.add_argument("--checkout", action="append", default=[])
    p.add_argument("trees", nargs="*",
                   help="NAME=DIR the build uses; a tree elsewhere is not cloned")

    p = sub.add_parser("pins")
    p.add_argument("--warn", action="store_true")
    p.add_argument("--commit-only", action="append", default=[],
                   help="NAME=DIR: only that the pinned commit is there")
    p.add_argument("trees", nargs="*")

    p = sub.add_parser("nolibc")
    p.add_argument("--git", required=True)
    p.add_argument("--out", required=True)

    p = sub.add_parser("version")
    p.add_argument("name")

    args = ap.parse_args()
    m = parse(args.manifest)
    if args.cmd == "import":
        cmd_import(m, args)
    elif args.cmd == "pins":
        cmd_pins(m, args)
    elif args.cmd == "nolibc":
        cmd_nolibc(m, args)
    elif args.cmd == "version":
        if args.name == "nolibc":
            print(m["nolibc"]["version"])
        else:
            print(m["repositories"][args.name]["version"])


if __name__ == "__main__":
    main()
