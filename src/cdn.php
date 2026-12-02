<?php
// Amazon CloudFront in front of TimeCapsule (individual work, docs/adr/0008-cloudfront.md).
//
// Browsers talk to the distribution in CLOUDFRONT_DOMAIN only (HTTPS). CloudFront sends
// pages to the ALB and serves CSS/JS from its cache. Attachments come from the private S3
// bucket through CloudFront (Origin Access Control), but only with a signed URL: the app
// checks who may see the capsule, then hands out a link that CloudFront accepts for a few
// minutes. The private signing key is a SecureString in Parameter Store, read with the
// task role (policy timecapsule-dev-app-cloudfront); it is never in the image or the repo.
//
// Settings (environment variables, see .env.example):
//   CLOUDFRONT_DOMAIN             dxxxx.cloudfront.net
//   CLOUDFRONT_KEY_PAIR_ID        ID of the public key in the distribution's key group
//   CLOUDFRONT_PRIVATE_KEY_PARAM  name of the SecureString with the private key (PEM)
//   CLOUDFRONT_DISTRIBUTION_ID    used to remove a deleted attachment from the edge caches
//   CLOUDFRONT_URL_TTL            lifetime of a signed link in seconds (default 300)
// Without CLOUDFRONT_DOMAIN (local run, CI smoke test) attachments use S3 presigned URLs.

function cdn_enabled(): bool
{
    return config('CLOUDFRONT_DOMAIN') !== null && config('CLOUDFRONT_KEY_PAIR_ID') !== null;
}

// The private key is read at most once per request and kept in memory only.
function cdn_private_key(): string
{
    static $pem = null;
    if ($pem === null) {
        $name = config('CLOUDFRONT_PRIVATE_KEY_PARAM');
        if ($name === null) {
            throw new RuntimeException('CLOUDFRONT_PRIVATE_KEY_PARAM is not configured.');
        }
        $ssm = new Aws\Ssm\SsmClient([
            'version' => 'latest',
            'region' => config('AWS_REGION', 'eu-central-1'),
        ]);
        $pem = (string) $ssm->getParameter(['Name' => $name, 'WithDecryption' => true])['Parameter']['Value'];
    }
    return $pem;
}

// https://<domain>/<key>?<query>&Expires=...&Signature=...&Key-Pair-Id=...
function cdn_signed_url(string $key, array $query = []): string
{
    $url = 'https://' . config('CLOUDFRONT_DOMAIN') . '/' . str_replace('%2F', '/', rawurlencode($key));
    if ($query !== []) {
        $url .= '?' . http_build_query($query, '', '&', PHP_QUERY_RFC3986);
    }
    $signer = new Aws\CloudFront\UrlSigner(config('CLOUDFRONT_KEY_PAIR_ID'), cdn_private_key());
    return $signer->getSignedUrl($url, time() + config_int('CLOUDFRONT_URL_TTL', 300));
}

// After a capsule is deleted, its file must not stay in the edge caches until the TTL ends.
// A failed invalidation is logged and does not stop the deletion: signed links expire anyway.
function cdn_forget(string $key): void
{
    $distributionId = config('CLOUDFRONT_DISTRIBUTION_ID');
    if ($distributionId === null) {
        return;
    }
    try {
        // CloudFront is a global service; its API endpoint is in us-east-1.
        $client = new Aws\CloudFront\CloudFrontClient(['version' => 'latest', 'region' => 'us-east-1']);
        $client->createInvalidation([
            'DistributionId' => $distributionId,
            'InvalidationBatch' => [
                'CallerReference' => bin2hex(random_bytes(8)),
                // "*" also drops the cached variants with other response-* query strings.
                'Paths' => ['Quantity' => 1, 'Items' => ['/' . $key . '*']],
            ],
        ]);
    } catch (Throwable $e) {
        error_log('CloudFront invalidation of /' . $key . ' failed: ' . $e->getMessage());
    }
}
