#!/usr/bin/env bash
set -euo pipefail

image_ref="${1:-}"
if [[ ! "${image_ref}" =~ ^[0-9]+\.dkr\.ecr\.[a-z0-9-]+\.amazonaws\.com/.+@sha256:[0-9a-f]{64}$ ]]; then
  echo "A full ECR image URI with sha256 digest is required" >&2
  exit 2
fi

state_dir=/opt/backend
nginx_config=/etc/nginx/conf.d/backend-upstream.conf
environment_file="${state_dir}/backend.env"
health_path=/health
container_port=3000

mkdir -p "${state_dir}"
touch "${state_dir}/current-image" "${state_dir}/previous-image"

current_color="$(cat "${state_dir}/current-color" 2>/dev/null || true)"
if [[ "${current_color}" == blue ]]; then
  candidate_color=green
  candidate_port=3002
else
  candidate_color=blue
  candidate_port=3001
fi

registry="${image_ref%%/*}"
region="$(cut -d. -f4 <<<"${registry}")"
aws ecr get-login-password --region "${region}" |
  docker login --username AWS --password-stdin "${registry}"
docker pull "${image_ref}"

pulled_digest="$(docker image inspect "${image_ref}" --format '{{index .RepoDigests 0}}')"
if [[ "${pulled_digest}" != "${image_ref}" ]]; then
  echo "Pulled image digest does not match requested digest" >&2
  exit 1
fi

candidate_name="backend-${candidate_color}"
docker rm --force "${candidate_name}" >/dev/null 2>&1 || true
docker run --detach \
  --name "${candidate_name}" \
  --restart unless-stopped \
  --env-file "${environment_file}" \
  --read-only \
  --tmpfs /tmp:rw,noexec,nosuid,size=64m \
  --memory 512m \
  --cpus 1.0 \
  --log-driver awslogs \
  --log-opt "awslogs-region=${region}" \
  --log-opt awslogs-group=/production/backend \
  --log-opt "awslogs-stream=${candidate_color}" \
  --publish "127.0.0.1:${candidate_port}:${container_port}" \
  "${image_ref}" >/dev/null

healthy=false
for _ in {1..30}; do
  if curl --fail --silent --max-time 2 \
    "http://127.0.0.1:${candidate_port}${health_path}" >/dev/null; then
    healthy=true
    break
  fi
  sleep 2
done

if [[ "${healthy}" != true ]]; then
  docker logs --tail 100 "${candidate_name}" >&2 || true
  docker rm --force "${candidate_name}" >/dev/null 2>&1 || true
  exit 1
fi

temporary_config="$(mktemp "${state_dir}/nginx-upstream.XXXXXX")"
printf 'upstream backend_app { server 127.0.0.1:%s; }\n' "${candidate_port}" >"${temporary_config}"
if [[ -f "${nginx_config}" ]]; then
  cp --archive "${nginx_config}" "${state_dir}/nginx-upstream.previous"
fi
install -o root -g root -m 0644 "${temporary_config}" "${nginx_config}"
rm -f "${temporary_config}"

if ! nginx -t || ! systemctl reload nginx; then
  if [[ -f "${state_dir}/nginx-upstream.previous" ]]; then
    install -o root -g root -m 0644 \
      "${state_dir}/nginx-upstream.previous" "${nginx_config}"
    systemctl reload nginx || true
  else
    rm -f "${nginx_config}"
  fi
  docker rm --force "${candidate_name}" >/dev/null 2>&1 || true
  exit 1
fi

current_image="$(cat "${state_dir}/current-image")"
printf '%s\n' "${current_image}" >"${state_dir}/previous-image.tmp"
mv "${state_dir}/previous-image.tmp" "${state_dir}/previous-image"
printf '%s\n' "${image_ref}" >"${state_dir}/current-image.tmp"
mv "${state_dir}/current-image.tmp" "${state_dir}/current-image"
printf '%s\n' "${current_color}" >"${state_dir}/previous-color.tmp"
mv "${state_dir}/previous-color.tmp" "${state_dir}/previous-color"
printf '%s\n' "${candidate_color}" >"${state_dir}/current-color.tmp"
mv "${state_dir}/current-color.tmp" "${state_dir}/current-color"

if [[ -n "${current_color}" && "${current_color}" != "${candidate_color}" ]]; then
  docker stop --time 30 "backend-${current_color}" >/dev/null 2>&1 || true
fi

echo "Deployed ${image_ref} to ${candidate_color}"
