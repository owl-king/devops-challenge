#!/usr/bin/env bash
set -euo pipefail

operation="${1:-}"
image_ref="${2:-}"

case "${operation}" in
  deploy)
    if [[ -z "${image_ref}" ]]; then
      echo "Usage: $0 deploy <ecr-image-uri@sha256:digest>" >&2
      exit 2
    fi
    remote_command="/opt/backend/bin/deploy.sh '${image_ref}'"
    ;;
  rollback)
    remote_command="/opt/backend/bin/rollback.sh"
    ;;
  *)
    echo "Usage: $0 <deploy|rollback> [image-ref]" >&2
    exit 2
    ;;
esac

: "${AWS_REGION:?AWS_REGION is required}"
: "${BACKEND_SSM_TARGET:?BACKEND_SSM_TARGET is required}"

mapfile -t instance_ids < <(
  aws ec2 describe-instances \
    --region "${AWS_REGION}" \
    --filters \
      "Name=tag:Application,Values=${BACKEND_SSM_TARGET}" \
      "Name=instance-state-name,Values=running" \
    --query 'Reservations[].Instances[].InstanceId' \
    --output text | tr '\t' '\n'
)

if [[ "${#instance_ids[@]}" -ne 1 ]]; then
  echo "Expected one running EC2 instance, found ${#instance_ids[@]}" >&2
  exit 1
fi

parameters="$(jq -cn --arg command "${remote_command}" '{commands:[$command]}')"
command_id="$(
  aws ssm send-command \
    --region "${AWS_REGION}" \
    --instance-ids "${instance_ids[0]}" \
    --document-name AWS-RunShellScript \
    --comment "Backend ${operation} from GitHub Actions" \
    --parameters "${parameters}" \
    --query 'Command.CommandId' \
    --output text
)"

set +e
aws ssm wait command-executed \
  --region "${AWS_REGION}" \
  --command-id "${command_id}" \
  --instance-id "${instance_ids[0]}"
wait_status=$?
set -e

aws ssm get-command-invocation \
  --region "${AWS_REGION}" \
  --command-id "${command_id}" \
  --instance-id "${instance_ids[0]}" \
  --query '{Status:Status,Output:StandardOutputContent,Error:StandardErrorContent}'

exit "${wait_status}"
