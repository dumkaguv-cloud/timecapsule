#!/usr/bin/env bash
# Remove everything the CloudFront scripts created (after the defense). The ALB listener
# and SG are opened again only if the ALB still exists. A distribution must be disabled and
# deployed before it can be deleted - this takes several minutes.
set -uo pipefail; source "$(dirname "$0")/00-env.sh"
read -r -p "Delete distribution $DIST_COMMENT, keys, policies and parameters? [y/N] " ok; [ "$ok" = y ] || exit 1

DIST="$(dist_id)"
if [ "$DIST" != "None" ]; then
    say "disable and delete distribution $DIST"
    CFG="$(mktemp)"; aws cloudfront get-distribution-config --id "$DIST" >"$CFG"
    if [ "$(jq -r .DistributionConfig.Enabled "$CFG")" = "true" ]; then
        jq '.DistributionConfig.Enabled = false | .DistributionConfig' "$CFG" >"$CFG.off"
        aws cloudfront update-distribution --id "$DIST" --if-match "$(jq -r .ETag "$CFG")" \
            --distribution-config "file://$CFG.off" >/dev/null
    fi
    aws cloudfront wait distribution-deployed --id "$DIST"
    aws cloudfront delete-distribution --id "$DIST" \
        --if-match "$(aws cloudfront get-distribution-config --id "$DIST" --query ETag --output text)" && echo deleted
    rm -f "$CFG" "$CFG.off"
fi

say "key group, public key, OAC, cache policies"
KG="$(key_group_id)"; [ "$KG" = "None" ] || aws cloudfront delete-key-group --id "$KG" \
    --if-match "$(aws cloudfront get-key-group --id "$KG" --query ETag --output text)"
KEY="$(public_key_id)"; [ "$KEY" = "None" ] || aws cloudfront delete-public-key --id "$KEY" \
    --if-match "$(aws cloudfront get-public-key --id "$KEY" --query ETag --output text)"
OAC="$(oac_id)"; [ "$OAC" = "None" ] || aws cloudfront delete-origin-access-control --id "$OAC" \
    --if-match "$(aws cloudfront get-origin-access-control --id "$OAC" --query ETag --output text)"
for name in "$STATIC_POLICY" "$UPLOADS_POLICY"; do
    ID="$(custom_cache_policy "$name")"; [ "$ID" = "None" ] || aws cloudfront delete-cache-policy --id "$ID" \
        --if-match "$(aws cloudfront get-cache-policy --id "$ID" --query ETag --output text)"
done

say "IAM policy and parameters"
ARN="arn:aws:iam::$ACCOUNT_ID:policy/$APP_POLICY"
aws iam detach-role-policy --role-name "$TASK_ROLE" --policy-arn "$ARN" 2>/dev/null
for v in $(aws iam list-policy-versions --policy-arn "$ARN" --query 'Versions[?IsDefaultVersion==`false`].VersionId' --output text 2>/dev/null); do
    aws iam delete-policy-version --policy-arn "$ARN" --version-id "$v"
done
aws iam delete-policy --policy-arn "$ARN" 2>/dev/null
aws ssm delete-parameters --names "$KEY_PARAM" "$SECRET_PARAM" --query 'DeletedParameters' --output text

say "bucket policy statement"
CURRENT="$(aws s3api get-bucket-policy --bucket "$BUCKET" --query Policy --output text)"
aws s3api put-bucket-policy --bucket "$BUCKET" --policy "$(jq '.Statement |= map(select(.Sid != "AllowCloudFrontReadUploads"))' <<<"$CURRENT")"

ALB_ARN="$(alb_arn)"
if [ "$ALB_ARN" != "None" ]; then
    say "open the ALB again (as in LR8)"
    SG="$(aws ec2 describe-security-groups --filters Name=group-name,Values="$ALB_SG_NAME" --query 'SecurityGroups[0].GroupId' --output text)"
    PL="$(aws ec2 describe-managed-prefix-lists --filters Name=prefix-list-name,Values=com.amazonaws.global.cloudfront.origin-facing --query 'PrefixLists[0].PrefixListId' --output text)"
    aws ec2 authorize-security-group-ingress --group-id "$SG" --protocol tcp --port 80 --cidr 0.0.0.0/0 >/dev/null 2>&1
    aws ec2 revoke-security-group-ingress --group-id "$SG" --ip-permissions "IpProtocol=tcp,FromPort=80,ToPort=80,PrefixListIds=[{PrefixListId=$PL}]" >/dev/null 2>&1
    LISTENER="$(aws elbv2 describe-listeners --load-balancer-arn "$ALB_ARN" --query 'Listeners[?Port==`80`].ListenerArn | [0]' --output text)"
    TG_ARN="$(aws elbv2 describe-target-groups --names "$TG_NAME" --query 'TargetGroups[0].TargetGroupArn' --output text)"
    aws elbv2 modify-listener --listener-arn "$LISTENER" --default-actions Type=forward,TargetGroupArn="$TG_ARN" >/dev/null
    for rule in $(aws elbv2 describe-rules --listener-arn "$LISTENER" --query 'Rules[?IsDefault==`false`].RuleArn' --output text); do
        aws elbv2 delete-rule --rule-arn "$rule"
    done
fi
echo "done. Remove the CLOUDFRONT_* variables from deploy/ecs/task-definition.json in the next release."
