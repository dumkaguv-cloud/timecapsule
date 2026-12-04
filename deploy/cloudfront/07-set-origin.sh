#!/usr/bin/env bash
# Start of a session: the ALB is deleted at the end of each session (lab8 90-pause.sh) and
# gets a NEW DNS name when lab8 91-resume.sh re-creates it. Point the distribution's "alb"
# origin to the current name and close the ALB again.
set -euo pipefail; source "$(dirname "$0")/00-env.sh"
DIST="$(dist_id)"; ALB_DNS="$(alb_dns)"
[ "$DIST" != "None" ] && [ "$ALB_DNS" != "None" ] || { echo "need both the distribution and the ALB"; exit 1; }

CFG="$(mktemp)"; trap 'rm -f "$CFG"' EXIT
aws cloudfront get-distribution-config --id "$DIST" >"$CFG"
ETAG="$(jq -r .ETag "$CFG")"
CURRENT="$(jq -r '.DistributionConfig.Origins.Items[] | select(.Id == "alb") | .DomainName' "$CFG")"
if [ "$CURRENT" = "$ALB_DNS" ]; then
    echo "origin already $ALB_DNS"
else
    jq --arg d "$ALB_DNS" '.DistributionConfig | (.Origins.Items[] | select(.Id == "alb") | .DomainName) = $d' "$CFG" >"$CFG.new"
    aws cloudfront update-distribution --id "$DIST" --if-match "$ETAG" --distribution-config "file://$CFG.new" \
        --query 'Distribution.Status' --output text
    rm -f "$CFG.new"
    echo "origin: $CURRENT -> $ALB_DNS"
fi
bash "$(dirname "$0")/06-alb-lockdown.sh"
