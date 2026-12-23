#!/usr/bin/env python3
"""Read landiskfuntime.repos: clone the trees, check them, export nolibc.

    repos.py import --src DIR [--base URL] [--reference DIR]
                    [--no-checkout NAME]... [--checkout NAME]... [NAME=DIR]...
    repos.py pins [--warn] [--commit-only NAME=DIR]... NAME=DIR...
    repos.py nolibc --git DIR --out DIR
    repos.py version NAME
    repos.py lock NAME=DIR...          write landiskfuntime.lock from trees

landiskfuntime.lock, when it exists, holds the exact commit of every entry,
and everything here uses it in place of the manifest's version: the manifest
says what to track (a branch, or a commit until the branch has it), the lock
says which commit that was when the lock was written. A branch moves; the
lock does not, so the same lock always builds the same card. `lock` writes it
from the trees the build used; --ignore-lock reads the manifest alone, which
is how `make update` moves to the branches' tips before locking again.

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


LOCK = "landiskfuntime.lock"


def apply_lock(m, path):
    """Replace each entry's version with its locked commit; keep the
    manifest's in "track"."""
    for repo in m["repositories"].values():
        repo["track"] = repo["version"]
    if not os.path.exists(path):
        return
    for lineno, raw in enumerate(open(path), 1):
        line = raw.split("#", 1)[0].split()
        if not line:
            continue
        if len(line) != 2 or not SHA.match(line[1]):
            sys.exit(f"{path}:{lineno}: not '<name> <40-digit commit>'")
        name, sha = line
        if name not in m["repositories"]:
            sys.exit(f"{path}:{lineno}: {name} is not in the manifest")
        track = m["repositories"][name]["track"]
        if SHA.match(track) and track != sha:
            sys.exit(f"{path}:{lineno}: {name} is pinned to {track[:12]} in the "
                     f"manifest and locked to {sha[:12]}; `make lock`")
        m["repositories"][name]["version"] = sha


def cmd_lock(m, args):
    lines = []
    for spec in args.trees:
        name, _, path = spec.partition("=")
        if name not in m["repositories"]:
            sys.exit(f"lock: {name} is not in the manifest")
        track = m["repositories"][name]["track"]
        if SHA.match(track):
            sha = track
        else:
            if not path:
                sys.exit(f"lock: {name} is set empty, so there is no tree to lock")
            sha = git(path, "rev-parse", "-q", "--verify", "HEAD", check=False,
                      quiet=True)
            if not sha:
                sys.exit(f"lock: no commit checked out in {path}")
            if dirty(path):
                sys.exit(f"lock: {path} has uncommitted changes")
            tip = resolve(path, track)
            if tip and git(path, "merge-base", "--is-ancestor", sha, tip,
                           check=False, quiet=True) is None:
                sys.exit(f"lock: {path} is at {sha[:12]}, which is not on {track}")
        lines.append(f"{name:18} {sha}  # {'pinned' if SHA.match(track) else track}")
    names = {spec.partition("=")[0] for spec in args.trees}
    missing = set(m["repositories"]) - names
    if missing:
        sys.exit(f"lock: no tree given for {' '.join(sorted(missing))}")
    with open(args.lock, "w") as f:
        f.write("# landiskfuntime.lock -- the exact commit of every entry in\n"
                "# landiskfuntime.repos, written by `make lock`. Commit it with any\n"
                "# change to the manifest or to what the branches point at.\n")
        f.write("\n".join(lines) + "\n")
    print(f"  lock:    {args.lock}, {len(lines)} entries")


def url_of(name, repo, base):
    """Where an entry is fetched from: its url, or <base>/<name>.git when a
    base is given (REPOS_BASE: take everything from one mirror)."""
    if base:
        return f"{base.rstrip('/')}/{name}.git"
    return repo["url"]


def is_public(url):
    return url.startswith("https://")


# import --shallow: fetch a pinned commit alone, without its history. For a
# throwaway clone (CI): the build reads trees with git archive and never
# needs history, and the kernel's is gigabytes. Not for a clone you work in:
# a shallow fetch into a full clone cuts its history off at that commit.
SHALLOW = []


def need(dest, sha, name, repo, base, what):
    """Make sure commit `sha` is in the clone at dest.

    From the entry's url if it has it, else from its mirror, saying so:
    a commit that is only on the mirror is one a rebuild from public
    sources would not find, and that is never to be quiet."""
    url = url_of(name, repo, base)
    if resolve(dest, sha) == sha:
        return
    # Just that commit and its history, not every branch: GitHub serves any
    # commit reachable from one of its branches.
    git(dest, "fetch", "-q", *SHALLOW, url, sha, check=False, quiet=True)
    if resolve(dest, sha) == sha:
        return
    mirror = repo.get("mirror")
    if base or not mirror:
        raise RuntimeError(f"{what} {sha[:12]} is not in {url}")
    print(f"  mirror:  {name} {what} {sha[:12]} is not on {url} yet; "
          f"fetching it from {mirror}")
    # The commit alone first; a mirror that will not serve a bare commit
    # gets asked for its branches instead.
    git(dest, "fetch", "-q", *SHALLOW, mirror, sha, check=False, quiet=True)
    if resolve(dest, sha) != sha:
        git(dest, "fetch", "-q", mirror, "+refs/heads/*:refs/remotes/mirror/*")
    if resolve(dest, sha) != sha:
        raise RuntimeError(f"{what} {sha[:12]} is neither in {url} nor in {mirror}")


# ----------------------------------------------------------------------- git
# A private repository asked for without credentials must fail, not wait
# for a password: the mirror is the next thing to try.
GIT_ENV = dict(os.environ, GIT_TERMINAL_PROMPT="0")


def git(path, *args, check=True, quiet=False):
    r = subprocess.run(("git", "-C", path) + args, text=True, env=GIT_ENV,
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
                         text=True, stdout=subprocess.PIPE, env=GIT_ENV,
                         stderr=subprocess.DEVNULL).stdout.split()
    return out[0] if out else None


def dirty(path):
    """Changes to tracked files. Untracked files are build output."""
    return bool(git(path, "status", "--porcelain", "--untracked-files=no"))


# -------------------------------------------------------------------- import
def cmd_import(m, args):
    if args.shallow:
        SHALLOW[:] = ["--depth=1"]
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
        url = url_of(name, repo, args.base)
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
                # An empty repository and a fetch, rather than a clone: a
                # locked commit is fetched alone with its history, not every
                # branch of a kernel tree.
                print(f"  new:     {name} <- {url}")
                subprocess.run(["git", "init", "-q", dest], check=True)
                if name == "linux" and args.reference:
                    # Borrow the objects of a clone already here.
                    alt = os.path.join(dest, ".git", "objects", "info", "alternates")
                    ref = os.path.abspath(args.reference)
                    objs = os.path.join(ref, ".git", "objects")
                    if not os.path.isdir(objs):
                        objs = os.path.join(ref, "objects")     # bare
                    with open(alt, "w") as f:
                        f.write(objs + "\n")
                git(dest, "remote", "add", "origin", url)
            if SHA.match(ver):
                need(dest, ver, name, repo, args.base, "commit")
            else:
                print(f"  fetch:   {name} <- {url} {ver}")
                git(dest, "fetch", "-q", url,
                    "+refs/heads/*:refs/remotes/origin/*")
            sha = resolve(dest, ver)
            if not sha:
                raise RuntimeError(f"{ver} is not in {url}")
            # nolibc is pinned apart, as a commit of this repository.
            if name == m["nolibc"].get("from"):
                need(dest, m["nolibc"]["version"], name, repo, args.base,
                     "nolibc pin")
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
            track = repo.get("track", ver)
            how = "pinned" if SHA.match(track) else \
                (f"{track}, locked" if SHA.match(ver) else track)
            print(f"           {name} at {sha[:12]} ({how})")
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
            tip = remote_tip(url_of(name, repos[name], args.base), ver) or want
            if head != tip:
                warnings.append(f"{name}: {path} is at {(head or 'nothing')[:12]}, "
                                f"{ver} is at {(tip or '?')[:12]}")
        if dirty(path):
            errors.append(f"{name}: {path} has uncommitted changes")
            return
        track = repos[name].get("track", ver)
        print(f"  pin:     {name:18} {head[:12]} {track if not SHA.match(track) else ''}")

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


# -------------------------------------------------------------------- public
def cmd_public(m, args):
    """Which locked commits a rebuild from public repositories would find.

    Asks each public url for the commit itself (a shallow fetch, blobs
    left behind, into a throwaway repository): GitHub serves only commits
    reachable from one of its branches, so success means it is there to
    stay. An entry whose url is not public is reported as such.

    Asked without credentials (no global or system git config, so no
    credential helper and no token rewriting urls): a private repository
    that this machine or a CI runner can read is still not public."""
    import tempfile
    todo = [(name, repo, repo["version"], "commit")
            for name, repo in m["repositories"].items()]
    n = m["nolibc"]
    todo.append((n["from"], m["repositories"][n["from"]], n["version"],
                 "nolibc pin"))
    missing = 0
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(["git", "init", "-q", "--bare", tmp], check=True)
        for name, repo, sha, what in todo:
            url = repo["url"]
            label = f"{name} {what}" if what != "commit" else name
            if not is_public(url):
                print(f"  public:  {label:22} {sha[:12]}  NO PUBLIC REPOSITORY ({url})")
                missing += 1
                continue
            r = subprocess.run(["git", "-C", tmp, "fetch", "-q", "--depth=1",
                                "--filter=blob:none", url, sha],
                               env=dict(GIT_ENV, GIT_CONFIG_GLOBAL=os.devnull,
                                        GIT_CONFIG_NOSYSTEM="1"),
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if r.returncode == 0:
                print(f"  public:  {label:22} {sha[:12]}  on {url}")
            else:
                print(f"  public:  {label:22} {sha[:12]}  NOT on {url} (or it is private); only on "
                      f"{repo.get('mirror', 'no mirror')}")
                missing += 1
    print(f"  public:  {len(todo) - missing} of {len(todo)} on public repositories")
    if missing and args.strict:
        sys.exit(1)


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
    ap.add_argument("--lock", default=LOCK)
    ap.add_argument("--ignore-lock", action="store_true",
                    help="the manifest's versions, not the lock's")
    ap.add_argument("--base", default=None,
                    help="fetch every entry from <base>/<name>.git instead")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("import")
    p.add_argument("--src", required=True)
    p.add_argument("--reference", default=None,
                   help="an existing linux repository to borrow objects from")
    p.add_argument("--no-checkout", action="append", default=[])
    p.add_argument("--checkout", action="append", default=[])
    p.add_argument("--shallow", action="store_true",
                   help="pinned commits without their history (throwaway clones)")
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

    p = sub.add_parser("public")
    p.add_argument("--strict", action="store_true",
                   help="exit 1 unless every commit is public")

    p = sub.add_parser("lock")
    p.add_argument("trees", nargs="*")

    args = ap.parse_args()
    m = parse(args.manifest)
    # lock writes the lock, so it reads the manifest alone: a manifest that
    # has just moved a pin disagrees with the old lock, which is the point.
    if args.ignore_lock or args.cmd == "lock":
        for repo in m["repositories"].values():
            repo["track"] = repo["version"]
    else:
        apply_lock(m, args.lock)
    if args.cmd == "import":
        cmd_import(m, args)
    elif args.cmd == "pins":
        cmd_pins(m, args)
    elif args.cmd == "nolibc":
        cmd_nolibc(m, args)
    elif args.cmd == "lock":
        cmd_lock(m, args)
    elif args.cmd == "public":
        cmd_public(m, args)
    elif args.cmd == "version":
        if args.name == "nolibc":
            print(m["nolibc"]["version"])
        else:
            print(m["repositories"][args.name]["version"])


if __name__ == "__main__":
    main()
