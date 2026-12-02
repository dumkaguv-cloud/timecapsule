#!/usr/bin/env bash
# Origin Access Control for S3, two cache policies, the shared origin secret.
set -euo pipefail; source "$(dirname "$0")/00-env.sh"

say "origin access control $OAC_NAME (CloudFront signs its requests to S3 with SigV4)"
if [ "$(oac_id)" = "None" ]; then
    aws cloudfront create-origin-access-control --origin-access-control-config \
        "Name=$OAC_NAME,Description=TimeCapsule uploads bucket,SigningProtocol=sigv4,SigningBehavior=always,OriginAccessControlOriginType=s3" \
        --query OriginAccessControl.Id --output text
else
    echo "exists: $(oac_id)"
fi

# Static files: cache key = path + "v" (release version), gzip/brotli, 1 day by default.
say "cache policy $STATIC_POLICY"
if [ "$(custom_cache_policy "$STATIC_POLICY")" = "None" ]; then
    aws cloudfront create-cache-policy --cache-policy-config '{
      "Name": "'"$STATIC_POLICY"'", "Comment": "TimeCapsule /css /js /vendor: key = path + ?v=<release>",
      "MinTTL": 1, "DefaultTTL": 86400, "MaxTTL": 31536000,
      "ParametersInCacheKeyAndForwardedToOrigin": {
        "EnableAcceptEncodingGzip": true, "EnableAcceptEncodingBrotli": true,
        "HeadersConfig": {"HeaderBehavior": "none"},
        "CookiesConfig": {"CookieBehavior": "none"},
        "QueryStringsConfig": {"QueryStringBehavior": "whitelist", "QueryStrings": {"Quantity": 1, "Items": ["v"]}}}}' \
        --query CachePolicy.Id --output text
else
    echo "exists: $(custom_cache_policy "$STATIC_POLICY")"
fi

# Attachments: the response-* parameters go to S3 (Content-Type / Content-Disposition) and
# are part of the key; the signature parameters are not, so every signed link to the same
# file shares one cached copy. 1 hour by default.
say "cache policy $UPLOADS_POLICY"
if [ "$(custom_cache_policy "$UPLOADS_POLICY")" = "None" ]; then
    aws cloudfront create-cache-policy --cache-policy-config '{
      "Name": "'"$UPLOADS_POLICY"'", "Comment": "TimeCapsule /uploads: key = path + response-* parameters",
      "MinTTL": 0, "DefaultTTL": 3600, "MaxTTL": 86400,
      "ParametersInCacheKeyAndForwardedToOrigin": {
        "EnableAcceptEncodingGzip": false, "EnableAcceptEncodingBrotli": false,
        "HeadersConfig": {"HeaderBehavior": "none"},
        "CookiesConfig": {"CookieBehavior": "none"},
        "QueryStringsConfig": {"QueryStringBehavior": "whitelist", "QueryStrings": {"Quantity": 2,
          "Items": ["response-content-disposition", "response-content-type"]}}}}' \
        --query CachePolicy.Id --output text
else
    echo "exists: $(custom_cache_policy "$UPLOADS_POLICY")"
fi

# CloudFront adds "X-Origin-Verify: <secret>" to every request to the ALB; the ALB forwards
# only requests that carry it (06-alb-lockdown.sh). The value is never printed.
say "origin secret $SECRET_PARAM"
if aws ssm get-parameter --name "$SECRET_PARAM" >/dev/null 2>&1; then
    echo "exists"
else
    aws ssm put-parameter --name "$SECRET_PARAM" --type SecureString \
        --description "TimeCapsule: X-Origin-Verify header value, CloudFront -> ALB" \
        --value "$(openssl rand -hex 24)" >/dev/null
    aws ssm add-tags-to-resource --resource-type Parameter --resource-id "$SECRET_PARAM" \
        --tags $(tags_kv cloudfront-origin-secret)
    echo "created"
fi
