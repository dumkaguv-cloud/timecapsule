#!/usr/bin/env bash
# Let ONLY this distribution read uploads/* from the private bucket (OAC). Public access
# stays blocked; existing statements (deny without HTTPS, ...) are kept.
set -euo pipefail; source "$(dirname "$0")/00-env.sh"
DIST="$(dist_id)"; [ "$DIST" != "None" ] || { echo "no distribution - run 03-distribution.sh"; exit 1; }

CURRENT="$(aws s3api get-bucket-policy --bucket "$BUCKET" --query Policy --output text 2>/dev/null || echo '{"Version":"2012-10-17","Statement":[]}')"
NEW="$(jq --arg b "$BUCKET" --arg arn "arn:aws:cloudfront::$ACCOUNT_ID:distribution/$DIST" '
  .Statement |= (map(select(.Sid != "AllowCloudFrontReadUploads")) + [{
    Sid: "AllowCloudFrontReadUploads", Effect: "Allow",
    Principal: {Service: "cloudfront.amazonaws.com"},
    Action: "s3:GetObject", Resource: "arn:aws:s3:::\($b)/uploads/*",
    Condition: {StringEquals: {"AWS:SourceArn": $arn}}}])' <<<"$CURRENT")"

say "bucket policy of $BUCKET"
aws s3api put-bucket-policy --bucket "$BUCKET" --policy "$NEW"
aws s3api get-bucket-policy --bucket "$BUCKET" --query Policy --output text \
    | jq '.Statement[] | {Sid, Effect, Action, Principal}' -c | mask
