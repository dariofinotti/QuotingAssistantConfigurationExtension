#!/usr/bin/env bash
# Deploys the Quoting Assistant Configuration Extension to a Revenue Cloud (RLM / QuantumBit) org.
#
#   scripts/deploy.sh -o <sf-org-alias> -u <run-as-username> [-e <contact-email>] [--skip-agent] [--dry-run]
#
# What it does (idempotent, safe to re-run):
#   1. Checks the target org already has the base RLM agent services (prerequisite).
#   2. Stages force-app/ with the org-specific placeholders filled in (the repo files are never edited).
#   3. Deploys Apex, flows, permission set, credentials and the External Client App; runs the extension's tests.
#   4. Assigns the RLM_HeadlessConfiguratorApi permission set to the run-as user and to you.
#   5. Publishes the Quoting Assistant agent as a new, INACTIVE version (never activates it).
# It cannot enter the OAuth client secret: see "Manual step" printed at the end.
set -euo pipefail

ORG="" ; RUN_AS="" ; EMAIL="" ; SKIP_AGENT=0 ; DRY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o|--target-org) ORG="$2"; shift 2 ;;
    -u|--run-as-user) RUN_AS="$2"; shift 2 ;;
    -e|--contact-email) EMAIL="$2"; shift 2 ;;
    --skip-agent) SKIP_AGENT=1; shift ;;
    --dry-run) DRY=1; shift ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$ORG" && -n "$RUN_AS" ]] || { echo "Usage: $0 -o <org> -u <run-as-username> [-e <email>] [--skip-agent] [--dry-run]" >&2; exit 2; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TESTS=(RLM_AI_BundleConfiguratorServiceTest RLM_AI_ConfigRuleMessagesTest RLM_AI_ProductAttributeSaveServiceTest)

org_json() { sf org display -o "$ORG" --json; }
INSTANCE_URL="$(org_json | python3 -c 'import json,sys;print(json.load(sys.stdin)["result"]["instanceUrl"].rstrip("/"))')"
ME="$(org_json | python3 -c 'import json,sys;print(json.load(sys.stdin)["result"]["username"])')"
EMAIL="${EMAIL:-$ME}"
echo "Org: $ORG | $INSTANCE_URL | deploying as $ME | run-as user: $RUN_AS"

echo "== 1/5 Prerequisite check"
BASE_COUNT="$(sf data query -o "$ORG" --json -q "SELECT COUNT() FROM ApexClass WHERE Name IN ('RLM_AI_ConfigServiceUtils','RLM_AI_ProductAttributeReadService','RLM_AI_QuoteLineItemLookupService')" \
  | python3 -c 'import json,sys;print(json.load(sys.stdin)["result"]["totalSize"])')"
[[ "$BASE_COUNT" == "3" ]] || { echo "Base RLM agent services are missing in $ORG. Deploy the base Quoting Assistant first (see README, Prerequisites)." >&2; exit 1; }

echo "== 2/5 Stage with org values"
STAGE="$(mktemp -d)"; trap 'rm -rf "$STAGE"' EXIT
cp -R "$ROOT/force-app" "$ROOT/sfdx-project.json" "$STAGE/"
grep -rl -e '__INSTANCE_URL__' -e '__CONTACT_EMAIL__' -e '__RUN_AS_USERNAME__' "$STAGE/force-app" | while read -r f; do
  python3 - "$f" "$INSTANCE_URL" "$EMAIL" "$RUN_AS" <<'PY'
import sys
p, url, email, user = sys.argv[1:5]
s = open(p).read().replace('__INSTANCE_URL__', url).replace('__CONTACT_EMAIL__', email).replace('__RUN_AS_USERNAME__', user)
open(p, 'w').write(s)
PY
done
! grep -rn '__[A-Z_]*__' "$STAGE/force-app" || { echo "Unresolved placeholder left in staged metadata" >&2; exit 1; }

echo "== 3/5 Deploy metadata + run tests"
TEST_ARGS=(); for t in "${TESTS[@]}"; do TEST_ARGS+=(-t "$t"); done
DEPLOY=(sf project deploy start -o "$ORG" -d "$STAGE/force-app" --test-level RunSpecifiedTests "${TEST_ARGS[@]}" --wait 30)
[[ "$DRY" == 1 ]] && DEPLOY+=(--dry-run)
"${DEPLOY[@]}"
[[ "$DRY" == 1 ]] && { echo "Dry run finished: validation only, nothing changed."; exit 0; }

echo "== Run extension tests (non-production orgs skip tests during deploy)"
TEST_RUN=(sf apex run test -o "$ORG" -r human -w 15); for t in "${TESTS[@]}"; do TEST_RUN+=(-n "$t"); done
"${TEST_RUN[@]}" | grep -E "Outcome|Pass Rate|Fail Rate|Tests Ran|Fail " || true

echo "== 4/5 Assign permission set"
for u in "$RUN_AS" "$ME"; do
  sf org assign permset -o "$ORG" -n RLM_HeadlessConfiguratorApi -b "$u" 2>&1 | grep -v -i warning || true
done

if [[ "$SKIP_AGENT" == 1 ]]; then echo "== 5/5 Agent publish skipped"; else
  echo "== 5/5 Publish agent (new inactive version)"
  PUB="$(mktemp -d)"; mkdir -p "$PUB/force-app/main/default"
  cp -R "$ROOT/agent/aiAuthoringBundles" "$PUB/force-app/main/default/"
  cp "$ROOT/sfdx-project.json" "$PUB/"
  (cd "$PUB" && sf agent publish authoring-bundle -o "$ORG" -n RLM_Quoting_Assistant --skip-retrieve)
  rm -rf "$PUB"
fi

cat <<EOF

Deploy complete. Manual step (cannot be automated: the secret is only shown in the UI):
  1. Setup > External Client App Manager > RLM Configurator API > Settings > OAuth Settings > Consumer Key and Secret
  2. Setup > Named Credentials > External Credentials > RLM Configurator API EC > Principals > RLM_ConfiguratorApi > Edit:
     paste the Consumer Key as Client ID and the Consumer Secret as Client Secret, then save.
  3. Verify:  sf apex run -o $ORG -f scripts/check_named_credential.apex   (expects HTTP 200)
  4. Activate when ready:  sf agent activate -o $ORG -n RLM_Quoting_Assistant
EOF
