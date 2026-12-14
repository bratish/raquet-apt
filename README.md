# Raquet APT repository

The signed package repository for [Raquet](https://github.com/bratish/raquet) on amd64 Debian and Ubuntu. This is a project-maintained repository, not part of Debian or Ubuntu's archives.

## Install

On Debian or Ubuntu **amd64**, download the package and install the local file. You don't need to add this repository:

```sh
curl -fLO https://bratish.github.io/raquet-apt/pool/main/r/raquet/raquet_0.2.0-1_amd64.deb
sudo apt install ./raquet_0.2.0-1_amd64.deb
```

Run `raquet --version` to check the install, then `raquet` to open it. Installing the file doesn't add an APT source. For the next release, download the new file or [set up APT updates](#apt-updates).

<details>
<summary>Check the downloaded file before installing</summary>

From the download directory, run:

```sh
echo '76fad492e5e4632163e8f937a2ac8815d9789b1d47284dab2b6d960546c0768e  raquet_0.2.0-1_amd64.deb' | sha256sum -c -
```

The expected result is `raquet_0.2.0-1_amd64.deb: OK`.

</details>

## APT updates

Add the signed repository once if you want to install Raquet by name and get new versions through your normal APT updates. Tested on Debian 12 and Ubuntu 22.04 (amd64).

<details>
<summary>Set up the signed APT source</summary>

You'll need `curl`, `gpg` and `ca-certificates`. Check the signing fingerprint against the [Raquet release notes](https://github.com/bratish/raquet/releases/tag/v0.2.0): `3509 9045 C246 90C7 E073 E096 C4F3 711C D91D 965B`.

```sh
(
  set -eu
  test "$(dpkg --print-architecture)" = amd64
  work=$(mktemp -d)
  cd "$work"
  url=https://bratish.github.io/raquet-apt
  curl -fsSL "$url/raquet-archive-keyring.gpg" -o raquet.gpg
  keys=$(gpg --homedir "$work" --batch --with-colons --show-keys raquet.gpg)
  actual=$(printf '%s\n' "$keys" | awk -F: '$1=="pub"{p=1; next} p && $1=="fpr"{print $10; p=0}')
  test "$actual" = 35099045C24690C7E073E096C4F3711CD91D965B
  sudo install -d -m 0755 /etc/apt/keyrings
  sudo install -m 0644 raquet.gpg /etc/apt/keyrings/raquet.gpg
  echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/raquet.gpg] $url stable main" |
    sudo tee /etc/apt/sources.list.d/raquet.list >/dev/null
  sudo apt-get -o APT::Update::Error-Mode=any update
  sudo apt install raquet
)
```

</details>

To uninstall either way, use `sudo apt remove raquet`. Your saved collections stay in your user directory.

## Rehearse

Run **Signed APT rehearsal** from the Actions tab. Fresh Debian 12 and Ubuntu 22.04 containers serve the archive over loopback under `/raquet-apt/`, using a throwaway key. They test rejection without the key, by-name installation, terminal startup, upgrade, purge, and preservation of user data. The job cannot deploy Pages. It does not save signing keys or upload a test feed.

The exact inputs come from [release candidate 48231978103](https://github.com/bratish/raquet/actions/runs/48231978103). Archive artifacts expire on December 23, 2026. Keep the two verified inputs separately if this rehearsal must be repeated; do not substitute an unverified rebuild. To repeat with retained files, put the `-1` and `-2` packages in `raquet-debian-amd64/` and `debian-upgrade-rehearsal-only/` respectively under an inputs directory, and use the read-only Docker mounts in [.github/workflows/rehearse.yml](.github/workflows/rehearse.yml). Revision 2 is a same-version upgrade fixture, **never a release**.

## Prepare a production snapshot

1. Use a trusted workstation with Python 3.9+, `ar`, GnuPG and `gpgv`. Build outside Git, into a new directory, from the reviewed `raquet_0.2.0-1_amd64.deb`. `archive.py` checks the locked SHA-256 before reading the control metadata. It does not execute the package.

   ```sh
   python3 archive.py build --packages /path/to/verified-debs --out /path/to/new-snapshot
   ```

2. Sign on the machine that holds the dedicated archive signing key. Set `SNAPSHOT` to the new directory and `FINGERPRINT` to the independently recorded full **production primary** key fingerprint. Never sign a test-upgrade snapshot for publication. Export only the public key:

   ```sh
   gpg --export "$FINGERPRINT" > "$SNAPSHOT/raquet-archive-keyring.gpg"
   gpg --local-user "$FINGERPRINT" --digest-algo SHA256 --clearsign \
     --output "$SNAPSHOT/dists/stable/InRelease" "$SNAPSHOT/dists/stable/Release"
   python3 archive.py verify --site "$SNAPSHOT" --fingerprint "$FINGERPRINT"
   ```

3. Keep the private key, its backup and revocation material **outside Git, Pages and Actions**. Verify the backup can be restored. Publish the public fingerprint on a separate trusted channel (for example the Raquet release page). Set the repository Actions **variable** `RAQUET_APT_FINGERPRINT` from that trusted fingerprint, not from the snapshot.
4. Only when authorized, commit the verified **public files only** under `snapshot/` on `main`. Run **Deploy production APT** manually with `publish-signed-stable`. It verifies the signature, signer, validity period, exact pool and index hashes and file allowlist before handing the snapshot to Pages. Only the final deploy job can write Pages. No workflow signs production metadata or publishes on a push.
5. From clean clients, verify the public key fingerprint, configure a scoped `Signed-By` keyring, and confirm `apt update`, by-name install, startup and removal from the real Pages URL. Publish the user instructions only after these pass. The expected base URL is `https://bratish.github.io/raquet-apt/`, suite `stable`, component `main`, architecture `amd64`. Do not use `apt-key`, `trusted=yes` or an unauthenticated fallback.

**Renewal:** signed metadata expires after 30 days, even if the package hasn't changed. Arrange renewal before launch (for example every two weeks): build a fresh snapshot from the approved bytes, sign, verify, and deploy. If it expires, renew it; do not disable APT expiry checks. For a new package, review its metadata and checksum, update the allowlist and repeat the rehearsal.
