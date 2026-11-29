#!/usr/bin/env bash
set -euo pipefail

METADATA="http://metadata.google.internal/computeMetadata/v1"

attribute() {
  curl -fsS --retry 5 --retry-connrefused -H "Metadata-Flavor: Google" "$METADATA/instance/attributes/$1"
}

attributes_etag() {
  curl -fsS --retry 5 --retry-connrefused -o /dev/null -D - -H "Metadata-Flavor: Google" "$METADATA/instance/attributes/?recursive=true" |
    tr -d '\r' | awk -F': ' 'tolower($1) == "etag" { print $2 }'
}

etag="$(attributes_etag)"
if [[ -z "$etag" ]]; then
  echo "metadata server returned no etag" >&2
  exit 1
fi

case "$(uname -m)" in
  x86_64) arch=amd64 ;;
  aarch64) arch=arm64 ;;
  *)
    echo "unsupported architecture: $(uname -m)" >&2
    exit 1
    ;;
esac

artifacts_url="$(attribute tailfed-artifacts-url)"
archive="tailfed-server_linux_$arch.tar.gz"

workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

curl -fsS --retry 5 -o "$workdir/checksums.txt" "$artifacts_url/checksums.txt"
curl -fsS --retry 5 -o "$workdir/$archive" "$artifacts_url/$archive"

(cd "$workdir" && grep -E "^[0-9a-f]{64}  $archive\$" checksums.txt | sha256sum --check --strict)

tar -xzf "$workdir/$archive" -C "$workdir" tailfed-server
install -m 0755 "$workdir/tailfed-server" /usr/local/bin/tailfed-server

install -d -m 0755 /etc/tailfed-server
attribute tailfed-config > /etc/tailfed-server/config.yml.new
chmod 0644 /etc/tailfed-server/config.yml.new
mv /etc/tailfed-server/config.yml.new /etc/tailfed-server/config.yml

cat > /etc/systemd/system/tailfed-server.service << 'EOF'
${chomp(file("${files}/tailfed-server.service"))}
EOF

cat > /usr/local/bin/tailfed-server-update << 'EOF'
${chomp(file("${files}/tailfed-server-update.sh"))}
EOF
chmod 0755 /usr/local/bin/tailfed-server-update

cat > /etc/systemd/system/tailfed-server-update.service << 'EOF'
${chomp(file("${files}/tailfed-server-update.service"))}
EOF

cat > /etc/systemd/system/tailfed-server-update.path << 'EOF'
${chomp(file("${files}/tailfed-server-update.path"))}
EOF

systemctl daemon-reload
systemctl enable tailfed-server.service
systemctl restart tailfed-server.service

install -d -m 0755 /var/lib/tailfed-server-update
printf '%s\n' "$etag" > /var/lib/tailfed-server-update/installed

systemctl enable --now tailfed-server-update.path
systemctl enable tailfed-server-update.service
systemctl restart --no-block tailfed-server-update.service
