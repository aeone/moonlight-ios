#!/usr/bin/env bash
# moonlight-ios's concierge command: ledger.sh in the shared concierge kit.
#
# The shared concierge kit does the work, with moonlight-ios's settings from
# tools/concierge.conf.
CONCIERGE_ROOT=$(git -C "$(dirname "$0")" rev-parse --show-toplevel) \
  exec "${CONCIERGE_KIT:-$HOME/lifestream/_projects/concierge-kit}/bin/$(basename "$0")" "$@"
