#!/usr/bin/env bash
# Close the way around CloudFront: plain http://<alb-dns> must not serve the app any more.
#   1. SG of the ALB: port 80 only from the AWS managed prefix list of CloudFront
#      origin-facing servers (instead of 0.0.0.0/0).
#   2. Listener HTTP:80: forward only requests with the right X-Origin-Verify header;
#      default action = 403 (another CloudFront distribution would pass the SG check).
# Run again after the ALB was re-created (lab8 06-alb.sh creates the open listener).
set -euo pipefail; source "$(dirname "$0")/00-env.sh"

ALB_ARN="$(alb_arn)"; [ "$ALB_ARN" != "None" ] || { echo "no ALB"; exit 1; }
SG="$(aws ec2 describe-security-groups --filters Name=group-name,Values="$ALB_SG_NAME" --query 'SecurityGroups[0].GroupId' --output text)"
PL="$(aws ec2 describe-managed-prefix-lists --filters Name=prefix-list-name,Values=com.amazonaws.global.cloudfront.origin-facing --query 'PrefixLists[0].PrefixListId' --output text)"

say "security group $ALB_SG_NAME: 80 only from CloudFront ($PL)"
aws ec2 authorize-security-group-ingress --group-id "$SG" --ip-permissions \
    "IpProtocol=tcp,FromPort=80,ToPort=80,PrefixListIds=[{PrefixListId=$PL,Description=CloudFront origin-facing}]" \
    >/dev/null 2>&1 && echo "added prefix list rule" || echo "prefix list rule already there"
aws ec2 revoke-security-group-ingress --group-id "$SG" --protocol tcp --port 80 --cidr 0.0.0.0/0 \
    >/dev/null 2>&1 && echo "removed 0.0.0.0/0:80" || echo "no 0.0.0.0/0:80 rule"
aws ec2 revoke-security-group-ingress --group-id "$SG" --ip-permissions \
    'IpProtocol=tcp,FromPort=80,ToPort=80,Ipv6Ranges=[{CidrIpv6=::/0}]' \
    >/dev/null 2>&1 && echo "removed ::/0:80" || true
aws ec2 describe-security-groups --group-ids "$SG" \
    --query 'SecurityGroups[0].IpPermissions[].{port:FromPort,cidr:IpRanges[].CidrIp,prefixLists:PrefixListIds[].PrefixListId}' --output json

say "listener HTTP:80: header rule + default 403"
LISTENER="$(aws elbv2 describe-listeners --load-balancer-arn "$ALB_ARN" --query 'Listeners[?Port==`80`].ListenerArn | [0]' --output text)"
TG_ARN="$(aws elbv2 describe-target-groups --names "$TG_NAME" --query 'TargetGroups[0].TargetGroupArn' --output text)"
SECRET="$(aws ssm get-parameter --name "$SECRET_PARAM" --with-decryption --query Parameter.Value --output text)"
for rule in $(aws elbv2 describe-rules --listener-arn "$LISTENER" --query 'Rules[?IsDefault==`false`].RuleArn' --output text); do
    aws elbv2 delete-rule --rule-arn "$rule"
done
aws elbv2 create-rule --listener-arn "$LISTENER" --priority 10 \
    --conditions "$(jq -nc --arg v "$SECRET" '[{Field: "http-header", HttpHeaderConfig: {HttpHeaderName: "X-Origin-Verify", Values: [$v]}}]')" \
    --actions Type=forward,TargetGroupArn="$TG_ARN" --tags $(tags_kv cloudfront-only) >/dev/null
aws elbv2 modify-listener --listener-arn "$LISTENER" --default-actions \
    '[{"Type":"fixed-response","FixedResponseConfig":{"StatusCode":"403","ContentType":"text/plain","MessageBody":"Direct access is not allowed. Use the CloudFront address."}}]' >/dev/null
aws elbv2 describe-rules --listener-arn "$LISTENER" \
    --query 'Rules[].{priority:Priority,if:Conditions[0].HttpHeaderConfig.HttpHeaderName,then:Actions[0].Type}' --output table
echo "(the header value is a secret and is not printed)"
