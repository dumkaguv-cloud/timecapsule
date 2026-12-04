#!/usr/bin/env bash
# Test data and checks for the attachment path through CloudFront (individual work, B2-B4).
#
#   bash demo-capsule.sh create <base-url>        register ind-demo@example.test (random
#        password, kept in ~/.ind-demo, never printed), create a PUBLIC capsule with a PNG
#        that opens in 2 minutes; prints the capsule id
#   bash demo-capsule.sh check <base-url> <id>    follow the attachment link as an anonymous
#        visitor and show what CloudFront does with good, changed and unsigned links
set -uo pipefail
CMD="${1:?usage: demo-capsule.sh create|check <base-url> [id]}"
BASE="${2:?base url}"; BASE="${BASE%/}"
STATE=~/.ind-demo; JAR=~/.ind-demo.cookies

token() { sed -n 's/.*name="_token" value="\([^"]*\)".*/\1/p' | head -n1; }

case "$CMD" in
create)
    umask 077
    [ -f "$STATE" ] || printf 'EMAIL=ind-demo@example.test\nPASS=%s\n' "$(openssl rand -hex 16)" >"$STATE"
    . "$STATE"; rm -f "$JAR"
    t="$(curl -s -c "$JAR" -b "$JAR" "$BASE/register" | token)"
    code="$(curl -s -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' --data-urlencode "_token=$t" \
        --data-urlencode "email=$EMAIL" --data-urlencode "password=$PASS" \
        --data-urlencode "password_confirmation=$PASS" "$BASE/register")"
    if [ "$code" != "302" ]; then          # already registered -> log in
        t="$(curl -s -c "$JAR" -b "$JAR" "$BASE/login" | token)"
        code="$(curl -s -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' --data-urlencode "_token=$t" \
            --data-urlencode "email=$EMAIL" --data-urlencode "password=$PASS" "$BASE/login")"
    fi
    echo "account $EMAIL: HTTP $code"
    # A 480x270 PNG (blue-violet gradient), made with the Python standard library only.
    python3 - <<'PY'
import struct, zlib
w, h = 480, 270
rows = b''.join(b'\x00' + b''.join(bytes((60 + x * 120 // w, 80 + y * 100 // h, 230)) for x in range(w)) for y in range(h))
chunk = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
open('/tmp/ind-demo.png', 'wb').write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0))
                                     + chunk(b'IDAT', zlib.compress(rows, 9)) + chunk(b'IEND', b''))
PY
    open_at="$(date -u -d '+2 minutes' +%Y-%m-%dT%H:%M:00.000Z)"
    t="$(curl -s -c "$JAR" -b "$JAR" "$BASE/capsules/new" | token)"
    loc="$(curl -s -c "$JAR" -b "$JAR" -o /dev/null -w '%{redirect_url}' -F "_token=$t" \
        -F "title=CloudFront demo $(date -u +%H:%M)" -F "message=Attachment served by CloudFront with a signed URL." \
        -F "open_at=${open_at%:00.000Z}" -F "open_at_utc=$open_at" -F "is_public=1" \
        -F "attachment=@/tmp/ind-demo.png;type=image/png" "$BASE/capsules")"
    echo "capsule created -> $loc (opens at $open_at)"
    curl -s -c "$JAR" -b "$JAR" "$BASE/" | grep -oE 'href="/capsules/[0-9]+"' | sort -u | tail -3
    ;;
check)
    ID="${3:?capsule id}"
    echo "== 1. GET $BASE/capsules/$ID/file (anonymous visitor, public opened capsule)"
    LINK="$(curl -s -o /dev/null -w '%{redirect_url}' "$BASE/capsules/$ID/file")"
    curl -s -o /dev/null -w '   -> %{http_code}\n' "$BASE/capsules/$ID/file"
    echo "   Location: $(sed -E 's/(Signature=.{12})[^&]*/\1.../' <<<"$LINK")"
    echo "== 2. the signed link, twice"
    for i in 1 2; do
        curl -s -o /dev/null -w '   %{http_code} %{content_type} %{size_download} bytes, x-cache: %header{x-cache}, %{time_total} s\n' "$LINK"
    done
    echo "== 3. the same link with one character of the signature changed"
    BAD="$(sed -E 's/(Signature=.)(.)/\1Z/' <<<"$LINK")"; [ "$BAD" != "$LINK" ] || BAD="$(sed -E 's/(Signature=.)(.)/\1Y/' <<<"$LINK")"
    curl -s -w '\n   -> %{http_code}\n' "$BAD" | grep -oE '<Message>[^<]*|-> [0-9]+' | sed 's/^/   /;s/<Message>//'
    echo "== 4. the same file without a signature"
    curl -s -w '\n   -> %{http_code}\n' "${LINK%%\?*}" | grep -oE '<Message>[^<]*|-> [0-9]+' | sed 's/^/   /;s/<Message>//'
    echo "== 5. the object straight from S3 (bucket is private, only the distribution may read)"
    KEY="${LINK#https://*/}"; KEY="${KEY%%\?*}"
    curl -s -w '\n   -> %{http_code}\n' "https://timecapsule-dev-uploads-dumkaguv.s3.eu-central-1.amazonaws.com/$KEY" \
        | grep -oE '<Code>[^<]*|-> [0-9]+' | sed 's/^/   /;s/<Code>//'
    ;;
esac
