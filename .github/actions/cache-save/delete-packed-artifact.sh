#!/usr/bin/env bash
# Deletes every copy of the run artifact CACHE_ARTIFACT names from this run,
# once the push stage has read it. An artifact belongs to the run rather than
# the attempt, so the listing holds every attempt's copy. A copy left behind
# only costs storage until its one day of retention ends, so a failure here
# warns and passes.
set -uo pipefail

warn() {
  echo "::warning title=CI cache handoff::$CACHE_ARTIFACT stays in the run for its one day of retention: $1"
  exit 0
}

api="${GITHUB_API_URL}/repos/${GITHUB_REPOSITORY}/actions"
name=$(jq -rn --arg name "$CACHE_ARTIFACT" '$name | @uri')
if ! listing=$(curl -fsS --connect-timeout 10 --max-time 30 -H "Authorization: Bearer $GH_TOKEN" \
  "$api/runs/$GITHUB_RUN_ID/artifacts?name=$name&per_page=100" 2>&1); then
  warn "the run's artifacts went unlisted: $listing"
fi
while read -r id; do
  [ -n "$id" ] || continue
  status=$(curl -sS --connect-timeout 10 --max-time 30 -o /dev/null -w '%{http_code}' -X DELETE \
    -H "Authorization: Bearer $GH_TOKEN" "$api/artifacts/$id")
  case $status in
    204 | 404) ;;
    *) warn "deleting copy $id answered HTTP $status" ;;
  esac
done < <(jq -r --arg name "$CACHE_ARTIFACT" '.artifacts[] | select(.name == $name) | .id' <<<"$listing")
