#!/usr/bin/env bash
# Policy timecapsule-dev-app-cloudfront (deploy/iam/timecapsule-dev-app-cloudfront.json)
# on the ECS task role: read ONE parameter (the signing key) and invalidate ONE distribution.
# The SecureString uses the AWS managed key aws/ssm, whose key policy already lets SSM
# decrypt for principals of this account - no kms:Decrypt statement is needed.
set -euo pipefail; source "$(dirname "$0")/00-env.sh"
DIST="$(dist_id)"; [ "$DIST" != "None" ] || { echo "no distribution - run 03-distribution.sh"; exit 1; }

DOC="$(sed -e "s/<ACCOUNT_ID>/$ACCOUNT_ID/g" -e "s/<DISTRIBUTION_ID>/$DIST/g" \
        "$(dirname "$0")/../iam/$APP_POLICY.json")"
ARN="arn:aws:iam::$ACCOUNT_ID:policy/$APP_POLICY"

say "policy $APP_POLICY"
if aws iam get-policy --policy-arn "$ARN" >/dev/null 2>&1; then
    # Keep at most 5 versions: drop the oldest non-default one before adding a new one.
    OLD="$(aws iam list-policy-versions --policy-arn "$ARN" --query 'Versions[?IsDefaultVersion==`false`].VersionId' --output text | awk '{print $NF}')"
    [ -z "$OLD" ] || aws iam delete-policy-version --policy-arn "$ARN" --version-id "$OLD"
    aws iam create-policy-version --policy-arn "$ARN" --policy-document "$DOC" --set-as-default \
        --query 'PolicyVersion.VersionId' --output text
else
    aws iam create-policy --policy-name "$APP_POLICY" --policy-document "$DOC" \
        --description "TimeCapsule app: sign CloudFront links (read key), invalidate deleted attachments" \
        --tags $(tags_kv "$APP_POLICY") --query Policy.Arn --output text | mask
fi
aws iam attach-role-policy --role-name "$TASK_ROLE" --policy-arn "$ARN"

say "policies of $TASK_ROLE"
aws iam list-attached-role-policies --role-name "$TASK_ROLE" --query 'AttachedPolicies[].PolicyName' --output text
aws iam get-policy-version --policy-arn "$ARN" \
    --version-id "$(aws iam get-policy --policy-arn "$ARN" --query Policy.DefaultVersionId --output text)" \
    --query 'PolicyVersion.Document' --output json | mask
