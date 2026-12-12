#!/usr/bin/env bash
# Run only inside a fresh amd64 Debian/Ubuntu container. Inputs are mounted read-only.
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
test -f /.dockerenv && test "$(id -u)" = 0 && test "$(dpkg --print-architecture)" = amd64 || exit 2
test ! -e /usr/bin/raquet
apt-get -q update
apt-get -q install -y --no-install-recommends ca-certificates binutils gpg gpg-agent gpgv python3 curl
tmp=$(mktemp -d)
chmod 755 "$tmp"
mkdir "$tmp/www" "$tmp/inputs"
cd "$tmp"
cp /inputs/raquet-debian-amd64/raquet_0.2.0-1_amd64.deb inputs/
cp /inputs/debian-upgrade-rehearsal-only/raquet_0.2.0-2_amd64.deb inputs/
export GNUPGHOME="$tmp/test-key"
install -d -m 700 "$GNUPGHOME"
gpg --batch --pinentry-mode loopback --passphrase '' --quick-gen-key \
  'Raquet disposable APT rehearsal (never publish)' rsa3072 sign 1d
fp=$(gpg --batch --with-colons --list-keys | awk -F: '$1=="fpr" {print $10; exit}')
archive=(python3 /tools/archive.py)
sign() {
  local root=$1
  gpg --batch --export "$fp" > "$root/raquet-archive-keyring.gpg"
  gpg --batch --local-user "$fp" --digest-algo SHA256 --clearsign \
    --output "$root/dists/stable/InRelease" "$root/dists/stable/Release"
}
must_fail() {
  if "$@" > "$tmp/rejection.log" 2>&1; then echo "Expected rejection: $*" >&2; exit 1; fi
}
"${archive[@]}" build --packages inputs --out v1
sign v1
"${archive[@]}" verify --site v1 --fingerprint "$fp"
must_fail "${archive[@]}" verify --site v1 --fingerprint 0000000000000000000000000000000000000000
cp -a v1 bad-index
printf '\nchanged\n' >> bad-index/dists/stable/main/binary-amd64/Packages
must_fail "${archive[@]}" verify --site bad-index --fingerprint "$fp"
ln -s "$tmp/v1" www/raquet-apt
runuser -u nobody -- python3 -u -m http.server 18765 --bind 127.0.0.1 --directory "$tmp/www" > http.log 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
url=http://127.0.0.1:18765/raquet-apt
curl -fsS --retry 10 --retry-connrefused "$url/dists/stable/InRelease" -o /dev/null
printf 'Types: deb\nURIs: %s/\nSuites: stable\nComponents: main\nArchitectures: amd64\nSigned-By: %s\n' \
  "$url" "$tmp/client.gpg" > client.sources
opts=(-o "Dir::Etc::sourcelist=$tmp/client.sources" -o Dir::Etc::sourceparts=-
      -o "Dir::State::lists=$tmp/lists" -o Acquire::Languages=none -o APT::Update::Error-Mode=any)
mkdir lists
must_fail apt-get "${opts[@]}" update
grep -Eiq 'NO_PUBKEY|public key|not readable|signature|not signed|couldn.t be verified' rejection.log
echo 'PASS: APT rejected the untrusted feed'
curl -fsS "$url/raquet-archive-keyring.gpg" -o client.gpg
test "$(gpg --batch --with-colons --show-keys client.gpg | awk -F: '$1=="fpr" {print $10; exit}')" = "$fp"
chmod 644 client.gpg
apt-get "${opts[@]}" update
apt-get "${opts[@]}" install -y --no-install-recommends raquet
test "$(dpkg-query -W -f='${Version}' raquet)" = 0.2.0-1
test "$(runuser -u nobody -- /usr/bin/raquet --version)" = 'raquet 0.2.0'
install -d -o nobody -g nogroup "$tmp/user-data"
(sleep 1; printf ':\025quit\r') | runuser -u nobody -- env RAQUET_DATA_DIR="$tmp/user-data" \
  RAQUET_CLIPBOARD=off TERM=xterm-256color timeout 15s script -qe -c /usr/bin/raquet /dev/null >/dev/null
sha256sum user-data/collections.json > saved-data.sha256
echo 'PASS: by-name install and terminal smoke test'
sleep 1  # HTTP validators have one-second resolution.
"${archive[@]}" build --packages inputs --out v2 --include-test-upgrade
sign v2
"${archive[@]}" verify --site v2 --fingerprint "$fp" --include-test-upgrade
must_fail "${archive[@]}" verify --site v2 --fingerprint "$fp"
ln -sfn "$tmp/v2" www/raquet-apt
apt-get "${opts[@]}" update
apt-get "${opts[@]}" install -y --only-upgrade raquet
test "$(dpkg-query -W -f='${Version}' raquet)" = 0.2.0-2
sha256sum -c saved-data.sha256
apt-get "${opts[@]}" purge -y raquet
test ! -e /usr/bin/raquet
sha256sum -c saved-data.sha256
grep -Fq 'GET /raquet-apt/pool/main/r/raquet/raquet_0.2.0-1_amd64.deb HTTP' http.log
grep -Fq 'GET /raquet-apt/pool/main/r/raquet/raquet_0.2.0-2_amd64.deb HTTP' http.log
echo 'PASS: signed upgrade, purge and saved data; production rejects QA revision'
