#!/usr/bin/env bash
# Metric of the individual work (B1/B3): how a first visit to the login page loads.
#
#   bash measure.sh <base-url> [views]      e.g.  bash measure.sh http://<alb-dns> 20
#
# One "view" = a fresh curl process (new TCP/TLS connection, nothing cached in the client)
# that downloads /login and every CSS/JS file the page links to, over one connection, the
# way a browser does on the first visit. For each view it prints:
#   - how many of those requests reached the ALB and the ECS tasks ("origin"): every
#     request without "X-Cache: Hit from cloudfront";
#   - the sum of the request times (seconds).
# The summary is the median over all views. Run from the same place before and after.
set -euo pipefail
BASE="${1:?usage: measure.sh <base-url> [views]}"; BASE="${BASE%/}"
VIEWS="${2:-20}"

# Asset URLs exactly as the page links them (with ?v=<version> after the change).
mapfile -t ASSETS < <(curl -sk "$BASE/login" \
    | grep -oE '(href|src)="/(css|js|vendor)/[^"]+"' \
    | sed -E 's/^(href|src)="//; s/"$//; s/&amp;/\&/g')
echo "base: $BASE   page: /login + ${#ASSETS[@]} files   views: $VIEWS   from: $(curl -s -m 3 https://checkip.amazonaws.com || echo '?')"

args=()
for path in /login "${ASSETS[@]}"; do args+=(-o /dev/null "$BASE$path"); done

times=(); origins=()
for i in $(seq 1 "$VIEWS"); do
    out="$(curl -sk -w '%{http_code} %{time_total} %header{x-cache}\n' "${args[@]}")"
    n="$(wc -l <<<"$out")"
    origin="$(grep -vci 'hit from cloudfront' <<<"$out" || true)"
    total="$(awk '{s += $2} END {printf "%.3f", s}' <<<"$out")"
    codes="$(awk '{printf "%s ", $1}' <<<"$out")"
    printf 'view %02d: %d requests, %d to origin, %s s   [%s]\n' "$i" "$n" "$origin" "$total" "${codes% }"
    times+=("$total"); origins+=("$origin")
done

median() { printf '%s\n' "$@" | sort -n | awk '{a[NR] = $1} END {print (NR % 2) ? a[(NR + 1) / 2] : (a[NR / 2] + a[NR / 2 + 1]) / 2}'; }
echo "median: $(median "${origins[@]}") requests to origin per view, $(median "${times[@]}") s per view"
