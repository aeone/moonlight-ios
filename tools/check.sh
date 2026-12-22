#!/usr/bin/env bash
# The merge bot's check for moonlight-ios (RGC2). lute can't build iOS, so:
#   1. the PC helper's tests, here (wow-helper/tests, no network or game needed);
#   2. CI's iOS build (scheme Moonlight, simulator, Debug, unsigned) on valkyrie, through its slot
#      script as DEPLOY.md requires: the commit's files go over ssh, and the submodules (upstream
#      Moonlight's moonlight-common-c with enet and nanors, and X1Kit) come from valkyrie's own
#      checkout, so long as it has the same submodule commits.
# valkyrie asleep or unreachable means no build, so no merge: the bot hands the branch back.
set -euo pipefail
cd "$(dirname "$0")/.."
# wow-helper/__pycache__ is tracked: writing it would leave the worktree modified, and finish.sh then refuses
export PYTHONDONTWRITEBYTECODE=1

if [ -d wow-helper/tests ]; then
  python3 -m unittest discover -s wow-helper/tests -p 'test_*.py' >/dev/null 2>&1 \
    || { python3 -m unittest discover -s wow-helper/tests -p 'test_*.py' 2>&1 | tail -20; echo "check: wow-helper tests failed" >&2; exit 1; }
  echo "wow-helper tests: ok"
fi

MAC=${MOONLIGHT_CHECK_MAC:-valkyrie}
SUBS=${MOONLIGHT_CHECK_SUBS:-Build/rgc2/laptop}     # on the Mac: a checkout with the submodules
PLACE=${MOONLIGHT_CHECK_PLACE:-Build/rgc2/check}    # on the Mac: where the commit is unpacked
SLOT=Build/lifestream/RGA8-dock_moshi-like-companion-app-for-herdr/app/slot.sh
m() { ssh -o BatchMode=yes -o ConnectTimeout=15 "$MAC" "$@"; }

m true 2>/dev/null || { echo "check: $MAC isn't reachable (asleep?), so there's no iOS build and no merge" >&2; exit 1; }

# The submodule commits this tree wants must be the ones valkyrie's checkout has.
want=$(git ls-tree -r HEAD | awk '$2 == "commit" { print $3, $4 }' | sort)
have=$(m "cd ~/$SUBS && git submodule status | sed 's/^.//' | awk '{ print \$1, \$2 }' | sort")
[ "$want" = "$have" ] || { echo "check: the submodules differ from ~/$SUBS on $MAC; update its submodules first" >&2
  diff <(echo "$want") <(echo "$have") >&2 || true; exit 1; }

git archive --format=tar HEAD | m "rm -rf ~/$PLACE && mkdir -p ~/$PLACE && tar -x -C ~/$PLACE"
while read -r _ path; do
  m "rsync -a --delete --exclude .git ~/$SUBS/$path/ ~/$PLACE/$path/" </dev/null   # ssh would eat the list
done <<<"$want"

log=$(mktemp); trap 'rm -f "$log"' EXIT
if m "cd ~/$PLACE && ~/$SLOT moonlight-check xcodebuild -project Moonlight.xcodeproj -scheme Moonlight \
      -configuration Debug -sdk iphonesimulator -derivedDataPath ~/$PLACE-dd CODE_SIGNING_ALLOWED=NO -quiet build" >"$log" 2>&1; then
  echo "iOS build on $MAC: ok"
else
  grep -E "error:|BUILD FAILED" "$log" | head -30 >&2 || tail -30 "$log" >&2
  echo "check: the iOS build failed on $MAC" >&2; exit 1
fi
echo "CHECKS PASSED"
