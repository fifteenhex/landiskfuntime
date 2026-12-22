#!/usr/bin/env python3
"""What a root was built from, written into the root.

Without this a box cannot be asked what it is running. These roots are
read-only erofs images with no package manager and no /etc, so there is
nothing on them that says where their binaries came from -- and working it
out afterwards means rebuilding candidate trees of every component and
comparing binary hashes until something matches. That was paid for once on
the USL-5P: four builds to establish that its smolutils was master as of a
date three weeks earlier.

So: the commit of every component that went in, and the sha256 of every
file, written to one text file that goes in the root beside them. A box can
then answer the question itself, and any binary on it can be traced back to
the tree that built it.

    stamp.py --out <file> --boards "<names>" --tar <root.tar> \\
             --component <name>=<dir> ...

NO BUILD TIMESTAMP, deliberately. A wall clock in here would make the root
different on every build of the same sources, and byte-for-byte
reproducibility is what let that USL-5P root be identified at all. What is
recorded instead is the date of the newest component commit, which says
much the same thing and is a property of the sources rather than of when
somebody happened to run make.
"""
import argparse
import hashlib
import os
import subprocess
import sys
import tarfile


def git(path, *args):
    """A git command in path, or None if it cannot be answered."""
    try:
        out = subprocess.run(("git", "-C", path) + args, check=True,
                             stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL)
    except (subprocess.CalledProcessError, FileNotFoundError):
        return None

    return out.stdout.decode(errors="replace").strip()


def component(name, path):
    """One component's provenance, as a dict of strings."""
    commit = git(path, "rev-parse", "--short=7", "HEAD")
    pin = os.path.join(path, ".pin")
    if commit is None and os.path.exists(pin):
        # Exported with git archive at a pinned commit (nolibc, the UAPI
        # headers): no git tree, but the commit is written beside it.
        return {"name": name, "commit": open(pin).read().strip()[:7],
                "branch": "(exported)", "state": "clean", "date": ""}
    if commit is None:
        return {"name": name, "commit": "?", "branch": "(not a git tree)",
                "state": "unknown", "date": ""}

    branch = git(path, "rev-parse", "--abbrev-ref", "HEAD") or "?"
    # Changes to tracked files: build output and caches in a tree are not a
    # change to what it is, and the rest of landiskfuntime counts the same way.
    dirty = git(path, "status", "--porcelain", "--untracked-files=no")
    date = git(path, "log", "-1", "--format=%cd", "--date=short") or ""

    if branch == "HEAD":
        # A detached worktree, which is how a component is usually checked
        # out when it is wanted at a published commit rather than at
        # somebody's branch. Name whatever ref is there, since "(detached)"
        # tells a reader nothing they can act on.
        # Full refnames, so that the HEAD aliases can be dropped: the short
        # name of refs/remotes/origin/HEAD is just "origin", which names
        # nothing useful and sorts first.
        at = git(path, "for-each-ref", "--points-at", "HEAD",
                 "--format=%(refname)") or ""
        refs = [r for r in at.split("\n") if r and not r.endswith("/HEAD")]
        branch = "(detached)"
        for r in refs:
            for prefix in ("refs/heads/", "refs/remotes/", "refs/tags/"):
                if r.startswith(prefix):
                    r = r[len(prefix):]
                    break
            branch = r
            break

    return {
        "name": name,
        "commit": commit,
        "branch": branch,
        # A dirty tree is the one thing that makes a commit a lie, so it is
        # recorded rather than quietly ignored.
        "state": "modified" if dirty else "clean",
        "date": date,
    }


def files_in(tar):
    """Every regular file in the tar, as (path, sha256), sorted by path."""
    out = []

    with tarfile.open(tar, "r") as t:
        for m in t:
            if not m.isfile():
                continue
            f = t.extractfile(m)
            h = hashlib.sha256()
            while True:
                chunk = f.read(65536)
                if not chunk:
                    break
                h.update(chunk)
            name = m.name if m.name.startswith("/") else "/" + m.name
            out.append((name, h.hexdigest()))

    return sorted(out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--boards", default="")
    ap.add_argument("--tar", required=True)
    ap.add_argument("--component", action="append", default=[],
                    metavar="NAME=DIR")
    a = ap.parse_args()

    comps = []
    for spec in a.component:
        if "=" not in spec:
            print("not a component: %s" % spec, file=sys.stderr)
            return 1
        name, path = spec.split("=", 1)
        if path:
            comps.append(component(name, path))

    newest = max((c["date"] for c in comps if c["date"]), default="")
    files = files_in(a.tar)

    with open(a.out, "w") as f:
        f.write("# What this root was built from. Written by "
                "landiskfuntime's tools/stamp.py.\n")
        f.write("#\n")
        f.write("# There is no build timestamp on purpose: this root is the "
                "same bytes every\n")
        f.write("# time it is built from the same commits, which is what "
                "makes an unlabelled\n")
        f.write("# one identifiable at all. 'sources' below is the newest "
                "commit date instead.\n")
        f.write("\n")
        f.write("boards   %s\n" % (a.boards or "unknown"))
        f.write("sources  %s\n" % (newest or "unknown"))
        f.write("\n")
        f.write("# component       commit   state     branch\n")
        for c in comps:
            f.write("%-17s %-8s %-9s %s\n"
                    % (c["name"], c["commit"], c["state"], c["branch"]))
        f.write("\n")
        f.write("# sha256 of every file in this root, as built. Compare with\n"
                "# sha256sum on the box, or with a rebuild of the commits "
                "above.\n")
        for path, digest in files:
            f.write("%s  %s\n" % (digest, path))

    print("  root:    %s, %d files from %d components"
          % (a.out, len(files), len(comps)))

    return 0


if __name__ == "__main__":
    sys.exit(main())
