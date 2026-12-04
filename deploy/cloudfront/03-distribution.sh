#!/usr/bin/env bash
# The distribution timecapsule-dev-cdn.
#   default (*)                 -> ALB, HTTP->HTTPS redirect, no caching, everything forwarded
#   /css/* /js/* /vendor/*      -> ALB, cached (policy timecapsule-dev-static)
#   /uploads/*                  -> S3 through OAC, signed URLs only (key group), cached
# Every response gets the managed security headers (HSTS, nosniff, frame options, ...).
set -euo pipefail; source "$(dirname "$0")/00-env.sh"

if [ "$(dist_id)" != "None" ]; then
    echo "distribution $DIST_COMMENT exists: $(dist_id) $(dist_dns)"; exit 0
fi

ALB_DNS="$(alb_dns)"; [ "$ALB_DNS" != "None" ] || { echo "no ALB $ALB_NAME - run lab8 06-alb.sh first"; exit 1; }
SECRET="$(aws ssm get-parameter --name "$SECRET_PARAM" --with-decryption --query Parameter.Value --output text)"
OAC="$(oac_id)"; KG="$(key_group_id)"
STATIC="$(custom_cache_policy "$STATIC_POLICY")"; UPLOADS="$(custom_cache_policy "$UPLOADS_POLICY")"
DISABLED="$(managed_cache_policy Managed-CachingDisabled)"
ALLVIEWER="$(managed_request_policy Managed-AllViewer)"
SECHEADERS="$(managed_headers_policy Managed-SecurityHeadersPolicy)"
for v in OAC KG STATIC UPLOADS DISABLED ALLVIEWER SECHEADERS; do
    [ "${!v}" != "None" ] || { echo "missing $v - run 01-keys.sh and 02-policies.sh"; exit 1; }
done

CFG="$(mktemp)"; trap 'rm -f "$CFG"' EXIT
jq -n --arg alb "$ALB_DNS" --arg secret "$SECRET" --arg s3 "$BUCKET.s3.$AWS_REGION.amazonaws.com" \
      --arg oac "$OAC" --arg kg "$KG" --arg static "$STATIC" --arg uploads "$UPLOADS" \
      --arg disabled "$DISABLED" --arg allviewer "$ALLVIEWER" --arg sec "$SECHEADERS" \
      --arg comment "$DIST_COMMENT" --arg ref "$DIST_COMMENT-$(date +%s)" --argjson tags "$TAGS_JSON" '
def get_head: {Quantity: 2, Items: ["GET", "HEAD"], CachedMethods: {Quantity: 2, Items: ["GET", "HEAD"]}};
def static_behavior($p): {PathPattern: $p, TargetOriginId: "alb", ViewerProtocolPolicy: "redirect-to-https",
    AllowedMethods: get_head, Compress: true, CachePolicyId: $static, ResponseHeadersPolicyId: $sec};
{
  DistributionConfig: {
    CallerReference: $ref, Comment: $comment, Enabled: true,
    PriceClass: "PriceClass_100", HttpVersion: "http2and3", IsIPV6Enabled: true,
    Origins: {Quantity: 2, Items: [
      {Id: "alb", DomainName: $alb,
       CustomHeaders: {Quantity: 1, Items: [{HeaderName: "X-Origin-Verify", HeaderValue: $secret}]},
       CustomOriginConfig: {HTTPPort: 80, HTTPSPort: 443, OriginProtocolPolicy: "http-only",
         OriginSslProtocols: {Quantity: 1, Items: ["TLSv1.2"]}, OriginReadTimeout: 30, OriginKeepaliveTimeout: 5}},
      {Id: "s3-uploads", DomainName: $s3, OriginAccessControlId: $oac, S3OriginConfig: {OriginAccessIdentity: ""}}]},
    DefaultCacheBehavior: {TargetOriginId: "alb", ViewerProtocolPolicy: "redirect-to-https",
      AllowedMethods: {Quantity: 7, Items: ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"],
                       CachedMethods: {Quantity: 2, Items: ["GET", "HEAD"]}},
      Compress: true, CachePolicyId: $disabled, OriginRequestPolicyId: $allviewer, ResponseHeadersPolicyId: $sec},
    CacheBehaviors: {Quantity: 4, Items: [
      static_behavior("/css/*"), static_behavior("/js/*"), static_behavior("/vendor/*"),
      {PathPattern: "/uploads/*", TargetOriginId: "s3-uploads", ViewerProtocolPolicy: "https-only",
       AllowedMethods: get_head, Compress: false, CachePolicyId: $uploads, ResponseHeadersPolicyId: $sec,
       TrustedKeyGroups: {Enabled: true, Quantity: 1, Items: [$kg]}}]},
    ViewerCertificate: {CloudFrontDefaultCertificate: true}
  },
  Tags: {Items: ($tags + [{Key: "Name", Value: $comment}])}
}' >"$CFG"

say "create distribution $DIST_COMMENT (origin: ALB $ALB_DNS + S3 $BUCKET)"
aws cloudfront create-distribution-with-tags --distribution-config-with-tags "file://$CFG" \
    --query 'Distribution.[Id,DomainName,Status]' --output text
echo "Deploying to the edge locations takes 3-10 minutes:"
echo "  aws cloudfront wait distribution-deployed --id \$(dist_id)"
