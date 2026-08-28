#!/usr/bin/env bash
set -euo pipefail

previous_image="$(cat /opt/backend/previous-image 2>/dev/null || true)"
if [[ -z "${previous_image}" ]]; then
  echo "No previous image is available" >&2
  exit 1
fi

exec /opt/backend/bin/deploy.sh "${previous_image}"
