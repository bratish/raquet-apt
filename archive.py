#!/usr/bin/env python3
"""Build an unsigned flat-file APT repository; verify a separately signed snapshot."""
import argparse
import gzip
import hashlib
import io
import re
import shutil
import subprocess
import tarfile
import tempfile
from datetime import datetime, timedelta, timezone
from email.utils import format_datetime, parsedate_to_datetime
from pathlib import Path

PACKAGE = "raquet_0.2.0-1_amd64.deb"
PRODUCTION = {PACKAGE: "76fad492e5e4632163e8f937a2ac8815d9789b1d47284dab2b6d960546c0768e"}
FIXTURE = {"raquet_0.2.0-2_amd64.deb": "7ceaafecbde2d96994a19005d5fb567b1a7438972a3fa8d446d6392dd9dd9989"}
POOL = Path("pool/main/r/raquet")
DIST = Path("dists/stable")
INDEX = Path("main/binary-amd64/Packages")
KEY = Path("raquet-archive-keyring.gpg")
LIFETIME = timedelta(days=30)


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def indexes(directory, packages):
    entries = []
    for name, digest in sorted(packages.items()):
        deb = directory / name
        payload = deb.read_bytes()
        require(sha(payload) == digest, f"unexpected package checksum: {name}")
        # Read the hash-pinned package's own control fields; never extract or run it.
        member = subprocess.check_output(["ar", "p", str(deb), "control.tar.gz"])
        with tarfile.open(fileobj=io.BytesIO(member), mode="r:gz") as tar:
            control = tar.extractfile("./control").read().decode().rstrip("\n")
        identity = {k: re.findall("^" + k + r": (.+)$", control, re.M)
                    for k in ("Package", "Version", "Architecture")}
        require(identity == dict(Package=["raquet"], Version=[name.split("_")[1]],
                                 Architecture=["amd64"]), f"unexpected package identity: {name}")
        entries.append(f"{control}\nFilename: {POOL}/{name}\nSize: {len(payload)}\nSHA256: {digest}\n\n")
    return "".join(entries).encode()


def release_text(date, files):
    header = ("Origin: Raquet\nLabel: Raquet\nSuite: stable\nCodename: stable\n"
              "Architectures: amd64\nComponents: main\n"
              f"Date: {format_datetime(date, usegmt=True)}\n"
              f"Valid-Until: {format_datetime(date + LIFETIME, usegmt=True)}\nSHA256:\n")
    return (header + "".join(f" {sha(data)} {len(data)} {name}\n"
                             for name, data in sorted(files.items()))).encode()


def build(args, packages):
    index = indexes(args.packages, packages)
    files = {str(INDEX): index, str(INDEX) + ".gz": gzip.compress(index, mtime=0)}
    root = args.out
    root.mkdir()  # Refuse to overwrite a previous snapshot.
    (root / POOL).mkdir(parents=True)
    (root / DIST / INDEX.parent).mkdir(parents=True)
    for name in packages:
        shutil.copyfile(args.packages / name, root / POOL / name)
    for name, data in files.items():
        (root / DIST / name).write_bytes(data)
    now = datetime.now(timezone.utc).replace(microsecond=0)
    (root / DIST / "Release").write_bytes(release_text(now, files))
    print(f"Unsigned snapshot: {root}; expires {now + LIFETIME:%Y-%m-%d %H:%M UTC}")


def verify(args, packages):
    require(args.site.is_dir() and not args.site.is_symlink(), "snapshot must be a real directory")
    root = args.site.resolve()
    fp = args.fingerprint.upper()
    require(re.fullmatch(r"[0-9A-F]{40}|[0-9A-F]{64}", fp), "supply the full pinned fingerprint")
    expected = ({POOL / n for n in packages} |
                {KEY, DIST / "Release", DIST / "InRelease", DIST / INDEX, DIST / (str(INDEX) + ".gz")})
    found = set()
    for path in root.rglob("*"):
        require(not path.is_symlink(), f"link in snapshot: {path}")
        if path.is_dir():
            continue
        require(path.is_file(), f"not a regular file: {path}")
        found.add(path.relative_to(root))
    require(found == expected, f"unexpected or missing snapshot files: {found ^ expected}")
    with tempfile.TemporaryDirectory() as scratch:
        key = root / KEY
        listing = subprocess.check_output(["gpg", "--no-options", "--homedir", scratch, "--batch",
                                           "--with-colons", "--show-keys", str(key)], text=True)
        records = [s.split(":") for s in listing.splitlines()]
        require(sum(r[0] == "pub" for r in records) == 1 and
                not any(r[0] in ("sec", "ssb") for r in records), "expected one public primary key only")
        require(next(r[9] for r in records if r[0] == "fpr") == fp, "archive key fingerprint differs")
        recovered = Path(scratch) / "verified"
        # gpgv verifies clearsigned input but not all versions extract its text.
        # Use an empty keyring and require the pinned signer, not Web-of-Trust status.
        gpg = ["gpg", "--no-options", "--homedir", scratch, "--batch", "--no-auto-key-retrieve"]
        subprocess.run([*gpg, "--import", str(key)], check=True)
        status = subprocess.check_output([*gpg, "--status-fd", "1", "--output", str(recovered),
                                          "--decrypt", str(root / DIST / "InRelease")], text=True)
        valid = [l.split() for l in status.splitlines() if l.startswith("[GNUPG:] VALIDSIG ")]
        require(not re.search(r"^\[GNUPG:\] (?:EXPKEYSIG|EXPSIG|REVKEYSIG|KEYEXPIRED|SIGEXPIRED)\b",
                              status, re.M), "expired or revoked signature/key")
        require(len(valid) == 1 and fp in (valid[0][2], valid[0][-1]), "unexpected metadata signer")
        release = (root / DIST / "Release").read_bytes()
        require(recovered.read_bytes() == release, "signed and unsigned Release differ")
    dates = re.findall(r"^Date: (.+)$", release.decode(), re.M)
    require(len(dates) == 1, "invalid Release date")
    date = parsedate_to_datetime(dates[0]).astimezone(timezone.utc)
    now = datetime.now(timezone.utc)
    require(date <= now + timedelta(seconds=10) and now < date + LIFETIME, "future or expired snapshot")
    files = {name: (root / DIST / name).read_bytes() for name in (str(INDEX), str(INDEX) + ".gz")}
    require(release_text(date, files) == release, "Release fields or index hashes differ")
    index = indexes(root / POOL, packages)
    require(index == files[str(INDEX)] == gzip.decompress(files[str(INDEX) + ".gz"]),
            "Packages indexes differ from pinned packages")
    print(f"Verified {len(packages)} package(s); signer {fp}; expires {date + LIFETIME:%Y-%m-%d %H:%M UTC}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    b = sub.add_parser("build")
    b.add_argument("--packages", type=Path, required=True, help="directory of verified .deb inputs")
    b.add_argument("--out", type=Path, required=True, help="new directory, must not already exist")
    v = sub.add_parser("verify")
    v.add_argument("--site", type=Path, required=True)
    v.add_argument("--fingerprint", required=True)
    for command in (b, v):
        command.add_argument("--include-test-upgrade", action="store_true",
                             help="include the pinned revision 2 fixture for local tests only")
    args = parser.parse_args()
    packages = dict(PRODUCTION)
    if args.include_test_upgrade:
        packages.update(FIXTURE)
    (build if args.command == "build" else verify)(args, packages)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as e:
        raise SystemExit(str(e))
