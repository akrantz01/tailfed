#!/usr/bin/env bash
set -euo pipefail

METADATA="http://metadata.google.internal/computeMetadata/v1"

attribute() {
  curl -fsS --retry 5 --retry-connrefused -H "Metadata-Flavor: Google" "${METADATA}/instance/attributes/$1"
}

attributes_etag() {
  curl -fsS --retry 5 --retry-connrefused -o /dev/null -D - -H "Metadata-Flavor: Google" "${METADATA}/instance/attributes/?recursive=true" |
    tr -d '\r' | awk -F': ' 'tolower($1) == "etag" { print $2 }'
}

etag="$(attributes_etag)"
if [[ -z "${etag}" ]]; then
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
archive="tailfed-server_linux_${arch}.tar.gz"

workdir="$(mktemp -d)"
trap 'rm -rf "${workdir}"' EXIT

curl -fsS --retry 5 -o "${workdir}/checksums.txt" "${artifacts_url}/checksums.txt"
curl -fsS --retry 5 -o "${workdir}/${archive}" "${artifacts_url}/${archive}"

(cd "${workdir}" && grep -E "^[0-9a-f]{64}  ${archive}\$" checksums.txt | sha256sum --check --strict)

tar -xzf "${workdir}/${archive}" -C "${workdir}" tailfed-server
install -m 0755 "${workdir}/tailfed-server" /usr/local/bin/tailfed-server

install -d -m 0755 /etc/tailfed-server
attribute tailfed-config > /etc/tailfed-server/config.yml.new
chmod 0644 /etc/tailfed-server/config.yml.new
mv /etc/tailfed-server/config.yml.new /etc/tailfed-server/config.yml

cat > /etc/systemd/system/tailfed-server.service << 'EOF'
[Unit]
Description=tailfed-server OpenID Connect provider
After=network-online.target
Wants=network-online.target

[Service]
Type=notify
WatchdogSec=30
ExecStart=/usr/local/bin/tailfed-server --config /etc/tailfed-server/config.yml --json
Restart=on-failure
RestartSec=5

User=tailfed-server
DynamicUser=true
StateDirectory=tailfed-server

NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictNamespaces=true
LockPersonality=true
MemoryDenyWriteExecute=true
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK
SystemCallArchitectures=native

[Install]
WantedBy=multi-user.target
EOF

cat > /usr/local/bin/tailfed-server-update << 'EOF'
#!/usr/bin/env bash
set -uo pipefail

url="http://metadata.google.internal/computeMetadata/v1/instance/attributes/?recursive=true&wait_for_change=true&timeout_sec=3600"
state="${STATE_DIRECTORY}/etag"

etag="$(cat "${state}" 2> /dev/null)"
installed="$(cat "${STATE_DIRECTORY}/installed" 2> /dev/null)"
if [[ -n "${installed}" && "${installed}" != "${etag}" ]]; then
  etag="${installed}"
fi

while true; do
  headers="$(curl -fsS -o /dev/null -D - -H "Metadata-Flavor: Google" "${url}&last_etag=${etag:-NONE}")" || {
    sleep 5
    continue
  }
  new="$(printf '%s' "${headers}" | tr -d '\r' | awk -F': ' 'tolower($1) == "etag" { print $2 }')"

  if [[ -n "${new}" && "${new}" != "${etag}" ]]; then
    printf '%s\n' "${new}" > "${state}"
    etag="${new}"
  fi
done
EOF
chmod 0755 /usr/local/bin/tailfed-server-update

cat > /etc/systemd/system/tailfed-server-update.service << 'EOF'
[Unit]
Description=Watch instance metadata for changes
After=network-online.target google-startup-scripts.service
Wants=network-online.target

[Service]
ExecStart=/usr/local/bin/tailfed-server-update
Restart=always
RestartSec=5

DynamicUser=true
StateDirectory=tailfed-server-update

NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictNamespaces=true
LockPersonality=true
MemoryDenyWriteExecute=true
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
SystemCallArchitectures=native

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/tailfed-server-update.path << 'EOF'
[Unit]
Description=Re-run the startup script when instance metadata changes

[Path]
PathChanged=/var/lib/private/tailfed-server-update/etag
Unit=google-startup-scripts.service

[Install]
WantedBy=paths.target
EOF

systemctl daemon-reload
systemctl enable tailfed-server.service
systemctl restart tailfed-server.service

install -d -m 0700 /var/lib/private
install -d -m 0755 /var/lib/private/tailfed-server-update
printf '%s\n' "${etag}" > /var/lib/private/tailfed-server-update/installed

systemctl enable --now tailfed-server-update.path
systemctl enable tailfed-server-update.service
systemctl restart --no-block tailfed-server-update.service
