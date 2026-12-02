#!/usr/bin/env bash
# Signing key for attachment links.
#   private key -> Parameter Store SecureString (read by the app with its task role)
#   public key  -> CloudFront public key + key group (the distribution trusts this group)
# The private key exists on disk only for a moment in a 0700 temp directory.
set -euo pipefail; source "$(dirname "$0")/00-env.sh"

say "key pair"
KEY_ID="$(public_key_id)"
if [ "$KEY_ID" = "None" ]; then
    umask 077; TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
    openssl genrsa -out "$TMP/private.pem" 2048 2>/dev/null
    openssl rsa -pubout -in "$TMP/private.pem" -out "$TMP/public.pem" 2>/dev/null
    aws ssm put-parameter --name "$KEY_PARAM" --type SecureString --overwrite \
        --description "TimeCapsule: private key that signs CloudFront links to attachments" \
        --value "file://$TMP/private.pem" >/dev/null
    aws ssm add-tags-to-resource --resource-type Parameter --resource-id "$KEY_PARAM" \
        --tags $(tags_kv cloudfront-private-key)
    KEY_ID="$(aws cloudfront create-public-key --public-key-config "$(jq -n \
        --arg name "$PUBKEY_NAME" --arg ref "$PUBKEY_NAME-$(date +%s)" --rawfile key "$TMP/public.pem" \
        '{CallerReference: $ref, Name: $name, EncodedKey: $key, Comment: "TimeCapsule: verifies signed links to attachments"}')" \
        --query PublicKey.Id --output text)"
    echo "created public key $KEY_ID, private key in $KEY_PARAM (SecureString)"
else
    echo "public key $PUBKEY_NAME exists: $KEY_ID"
fi

say "key group"
KG_ID="$(key_group_id)"
if [ "$KG_ID" = "None" ]; then
    KG_ID="$(aws cloudfront create-key-group --key-group-config \
        "{\"Name\":\"$KEYGROUP_NAME\",\"Items\":[\"$KEY_ID\"],\"Comment\":\"TimeCapsule attachments\"}" \
        --query KeyGroup.Id --output text)"
    echo "created key group $KG_ID"
else
    echo "key group $KEYGROUP_NAME exists: $KG_ID"
fi
echo "CLOUDFRONT_KEY_PAIR_ID=$KEY_ID"
