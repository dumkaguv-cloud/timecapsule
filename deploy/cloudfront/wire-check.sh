#!/usr/bin/env bash
# Metric of the individual work (B1/B3): can someone on the network read the password?
#
#   bash wire-check.sh <base-url>         e.g.  bash wire-check.sh http://<alb-dns>
#
# 1. Is there HTTPS at all, and what does plain http:// answer?
# 2. Which flags does the session cookie have (Secure / HttpOnly), is there HSTS?
# 3. Sends the login form with a made-up password while tcpdump records the packets
#    of this machine, then searches the recording for the password. Found = anybody on
#    the path (Wi-Fi, provider, ...) could read it too.
set -uo pipefail
BASE="${1:?usage: wire-check.sh <base-url>}"; BASE="${BASE%/}"
HOST="${BASE#*://}"
SECRET="Demo-Pa55-$RANDOM"

echo "== 1. protocols for $HOST"
for scheme in http https; do
    r="$(curl -s -o /dev/null -m 5 -w '%{http_code} %header{location}' "$scheme://$HOST/login")" \
        && echo "   $scheme://$HOST/login -> $r" \
        || echo "   $scheme://$HOST/login -> no answer (curl exit $?)"
done

echo "== 2. response headers of $BASE/login"
curl -sk -o /dev/null -D - -m 5 "$BASE/login" \
    | grep -iE '^(set-cookie|strict-transport-security)' \
    | sed -E 's/(timecapsule_session=)[^;]*/\1<id>/'
curl -sk -o /dev/null -D - -m 5 "$BASE/login" | grep -qi '^strict-transport-security' \
    || echo "   (no Strict-Transport-Security header)"

echo "== 3. login form with password '$SECRET' sent to $BASE/login, recorded with tcpdump"
command -v tcpdump >/dev/null || sudo dnf -y -q install tcpdump >/dev/null 2>&1
CAP="$(mktemp)"
sudo tcpdump -i any -A -s 0 -U 'tcp port 80 or tcp port 443' >"$CAP" 2>/dev/null &
TCPDUMP=$!
sleep 2
curl -sk -o /dev/null -m 10 -w "   POST /login -> %{http_code} over %{scheme}\n" \
    --data-urlencode "email=demo@example.test" --data-urlencode "password=$SECRET" "$BASE/login"
sleep 2
sudo kill "$TCPDUMP" 2>/dev/null; wait "$TCPDUMP" 2>/dev/null
echo "   packets recorded: $(grep -c ' IP ' "$CAP")"
if grep -a -o "password=$SECRET" "$CAP" | head -1 | grep -q .; then
    echo "   FOUND in the recording:"
    grep -a -o "email=[^ ]*password=$SECRET" "$CAP" | head -1 | sed 's/^/     /'
else
    echo "   password NOT found in the recording (the traffic is encrypted)"
fi
sudo rm -f "$CAP"
