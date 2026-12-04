#!/usr/bin/env bash
# Task B4 (and the defense): break the app's access to CloudFront signing and back.
#
#   bash b4-break.sh break      new default version of timecapsule-dev-app-cloudfront
#                               WITHOUT ssm:GetParameter -> the app cannot read the key
#   bash b4-break.sh status     what a visitor gets from the main pages right now
#   bash b4-break.sh restore    the full policy again (same as 05-app-policy.sh)
# IAM changes reach the tasks in a few seconds; nothing is restarted.
set -uo pipefail; source "$(dirname "$0")/00-env.sh" >/dev/null
ARN="arn:aws:iam::$ACCOUNT_ID:policy/$APP_POLICY"
CF="https://$(dist_dns)"

status() {
    date -u
    for p in /login /wall /capsules/19 /capsules/19/file; do
        code="$(curl -s -o /tmp/b4.html -w '%{http_code}' "$CF$p")"
        printf '   %-20s -> %s  %s\n' "$p" "$code" "$(grep -oE '<title>[^<]*' /tmp/b4.html | sed 's/<title>//')"
    done
}

case "${1:-status}" in
break)
    OLD="$(aws iam list-policy-versions --policy-arn "$ARN" --query 'Versions[?IsDefaultVersion==`false`].VersionId' --output text | awk '{print $NF}')"
    [ -z "$OLD" ] || aws iam delete-policy-version --policy-arn "$ARN" --version-id "$OLD"
    DOC="$(sed -e "s/<ACCOUNT_ID>/$ACCOUNT_ID/g" -e "s/<DISTRIBUTION_ID>/$(dist_id)/g" "$(dirname "$0")/../iam/$APP_POLICY.json" \
           | jq -c '.Statement |= map(select(.Sid != "ReadAttachmentSigningKey"))')"
    say "B4: ssm:GetParameter removed from $APP_POLICY"
    aws iam create-policy-version --policy-arn "$ARN" --policy-document "$DOC" --set-as-default \
        --query PolicyVersion.VersionId --output text
    aws iam get-policy-version --policy-arn "$ARN" \
        --version-id "$(aws iam get-policy --policy-arn "$ARN" --query Policy.DefaultVersionId --output text)" \
        --query 'PolicyVersion.Document.Statement[].[Sid,Action]' --output text
    sleep 15; say "what a visitor gets"; status ;;
restore)
    bash "$(dirname "$0")/05-app-policy.sh" >/dev/null && echo "policy restored"
    sleep 15; say "what a visitor gets"; status ;;
*)  status ;;
esac
