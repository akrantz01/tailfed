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
  headers="$(curl -fsS -o /dev/null -D - -H "Metadata-Flavor: Google" "${url}&last_etag=${etag:-0}")" || {
    sleep 5
    continue
  }
  new="$(printf '%s' "${headers}" | tr -d '\r' | awk -F': ' 'tolower($1) == "etag" { print $2 }')"

  if [[ -n "${new}" && "${new}" != "${etag}" ]]; then
    printf '%s\n' "${new}" > "${state}"
    etag="${new}"
  fi
done
