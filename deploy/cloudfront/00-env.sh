# Common settings for the CloudFront scripts (individual work). Do not run - source it:
#   cd deploy/cloudfront && source ./00-env.sh
# Run in AWS CloudShell (eu-central-1). Output that may contain ARNs goes through "mask".

export AWS_REGION=eu-central-1 AWS_DEFAULT_REGION=eu-central-1 AWS_PAGER=""
P=timecapsule-dev

mask() { sed 's/[0-9]\{12\}/<acct>/g'; }
say()  { printf '\n\033[1m== %s\033[0m\n' "$*"; }

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"

BUCKET=timecapsule-dev-uploads-dumkaguv
ALB_NAME=$P-alb
TG_NAME=$P-ecs-tg
ALB_SG_NAME=$P-alb-sg
TASK_ROLE=$P-ecs-task-role
APP_POLICY=$P-app-cloudfront                          # policy of the app (task role)
KEY_PARAM=/timecapsule/dev/cloudfront-private-key     # SecureString, PEM of the signing key
SECRET_PARAM=/timecapsule/dev/cloudfront-origin-secret # value of X-Origin-Verify
PUBKEY_NAME=$P-uploads-key
KEYGROUP_NAME=$P-uploads-kg
OAC_NAME=$P-uploads-oac
STATIC_POLICY=$P-static
UPLOADS_POLICY=$P-uploads
DIST_COMMENT=$P-cdn                                   # the distribution is found by its comment

# Tags: same as LR3-LR8 plus Lab=individual.
TAGS_JSON='[{"Key":"Project","Value":"timecapsule"},{"Key":"Environment","Value":"dev"},{"Key":"Owner","Value":"dumkaguv"},{"Key":"Lab","Value":"individual"}]'
tags_kv() { echo "Key=Project,Value=timecapsule Key=Environment,Value=dev Key=Owner,Value=dumkaguv Key=Lab,Value=individual Key=Name,Value=$1"; }

dist_id()  { aws cloudfront list-distributions --query "DistributionList.Items[?Comment=='$DIST_COMMENT'].Id | [0]" --output text; }
dist_dns() { aws cloudfront list-distributions --query "DistributionList.Items[?Comment=='$DIST_COMMENT'].DomainName | [0]" --output text; }
alb_arn()  { aws elbv2 describe-load-balancers --names "$ALB_NAME" --query 'LoadBalancers[0].LoadBalancerArn' --output text 2>/dev/null || echo None; }
alb_dns()  { aws elbv2 describe-load-balancers --names "$ALB_NAME" --query 'LoadBalancers[0].DNSName' --output text 2>/dev/null || echo None; }
managed_cache_policy()   { aws cloudfront list-cache-policies --type managed --query "CachePolicyList.Items[?CachePolicy.CachePolicyConfig.Name=='$1'].CachePolicy.Id | [0]" --output text; }
custom_cache_policy()    { aws cloudfront list-cache-policies --type custom --query "CachePolicyList.Items[?CachePolicy.CachePolicyConfig.Name=='$1'].CachePolicy.Id | [0]" --output text; }
managed_request_policy() { aws cloudfront list-origin-request-policies --type managed --query "OriginRequestPolicyList.Items[?OriginRequestPolicy.OriginRequestPolicyConfig.Name=='$1'].OriginRequestPolicy.Id | [0]" --output text; }
managed_headers_policy() { aws cloudfront list-response-headers-policies --type managed --query "ResponseHeadersPolicyList.Items[?ResponseHeadersPolicy.ResponseHeadersPolicyConfig.Name=='$1'].ResponseHeadersPolicy.Id | [0]" --output text; }
public_key_id() { aws cloudfront list-public-keys --query "PublicKeyList.Items[?Name=='$PUBKEY_NAME'].Id | [0]" --output text; }
key_group_id()  { aws cloudfront list-key-groups --query "KeyGroupList.Items[?KeyGroup.KeyGroupConfig.Name=='$KEYGROUP_NAME'].KeyGroup.Id | [0]" --output text; }
oac_id()        { aws cloudfront list-origin-access-controls --query "OriginAccessControlList.Items[?Name=='$OAC_NAME'].Id | [0]" --output text; }
