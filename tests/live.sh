#!/usr/bin/env bash
# This test modifies APT configuration only inside a fresh disposable container.
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
test -f /.dockerenv && test "$(id -u)" = 0 && test "$(dpkg --print-architecture)" = amd64 || exit 2
test ! -e /usr/bin/raquet && test ! -e /etc/apt/sources.list.d/raquet.list || exit 2
: "${FINGERPRINT:?missing production key fingerprint}"
url=https://bratish.github.io/raquet-apt
apt-get -q -o APT::Update::Error-Mode=any update
apt-get -q install -y --no-install-recommends ca-certificates curl gpg util-linux
tmp=$(mktemp -d)
cd "$tmp"
export GNUPGHOME="$tmp/gpg"
install -d -m 700 "$GNUPGHOME"
curl -fsSL --retry 4 "$url/raquet-archive-keyring.gpg" -o key.gpg
# Accept exactly the independently pinned primary, not an extra primary in the same keyring.
actual=$(gpg --batch --with-colons --show-keys key.gpg |
  awk -F: '$1=="pub"{p=1; next} p && $1=="fpr"{print $10; p=0}')
test "$actual" = "$FINGERPRINT"
install -d -m 0755 /etc/apt/keyrings
install -m 0644 key.gpg /etc/apt/keyrings/raquet.gpg
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/raquet.gpg] $url stable main" > /etc/apt/sources.list.d/raquet.list
apt-get -q -o APT::Update::Error-Mode=any update
apt-cache policy raquet
apt-get --print-uris --yes install raquet | grep -F "'$url/pool/main/r/raquet/raquet_0.2.0-1_amd64.deb'"
apt-get -q install -y --no-install-recommends raquet
test "$(dpkg-query -W -f='${Version}' raquet)" = 0.2.0-1
test "$(runuser -u nobody -- /usr/bin/raquet --version)" = 'raquet 0.2.0'
chmod 755 "$tmp"
install -d -o nobody -g nogroup "$tmp/data"
(sleep 1; printf ':\025quit\r') | runuser -u nobody -- env RAQUET_DATA_DIR="$tmp/data" \
  RAQUET_CLIPBOARD=off TERM=xterm-256color timeout 15s script -qe -c /usr/bin/raquet /dev/null >/dev/null
sha256sum data/collections.json > data.sha256
apt-get -q purge -y raquet
test ! -e /usr/bin/raquet
sha256sum -c data.sha256
echo 'PASS: production APT install by name, expected version, terminal launch/quit, purge and saved collections'
