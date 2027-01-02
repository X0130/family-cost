#!/usr/bin/env bash
set -euo pipefail
umask 077
[[ "${GITHUB_REF:-}" == refs/heads/codex/i4-trial-experience && "${RUNNER_OS:-}" == macOS ]]
[[ "$1" == check || "$1" == simulate ]]
[[ "$(git rev-parse HEAD)" == "${GITHUB_SHA:?}" ]]
start=$SECONDS
python3 scripts/testflight_checks.py
(
  cd FamilyCost
  swiftc -D POCKET_TESTS -parse-as-library Sources/Parser/{PaymentLayoutParser,BankTextParser,PocketStatement}.swift Tests/ParserSelfVerify.swift -o "$RUNNER_TEMP/payment"
  "$RUNNER_TEMP/payment"
  swiftc -target "$(uname -m)-apple-macosx14.0" -parse-as-library Sources/Models/PocketReminder.swift Tests/PocketReminderChecks.swift -o "$RUNNER_TEMP/reminder"
  "$RUNNER_TEMP/reminder"
  swiftc -parse-as-library Sources/Models/MoneyFormat.swift Sources/Parser/SpokenEntry.swift Tests/EntrySelfVerify.swift -o "$RUNNER_TEMP/entry"
  "$RUNNER_TEMP/entry"
  swiftc -parse-as-library Sources/Models/CashFlowSeries.swift Tests/CashFlowChecks.swift -o "$RUNNER_TEMP/cashflow"
  "$RUNNER_TEMP/cashflow"
  swiftc -parse-as-library Sources/Models/{MoneyFormat,Portfolio,MarketFeed}.swift Sources/Parser/{HoldingScan,HoldingVision}.swift Tests/{PortfolioSelfVerify,HoldingImportChecks}.swift -o "$RUNNER_TEMP/portfolio"
  "$RUNNER_TEMP/portfolio"
)
echo "Self-checks: $((SECONDS-start))s" >> "$GITHUB_STEP_SUMMARY"

# Configuration rewrites the bundle IDs, entitlements and Swift widget source.
# Never sign a checkout that has been edited for a simulator or unsigned archive.
prepare() {
  mkdir "$1"
  git archive "$GITHUB_SHA" -- FamilyCost scripts | tar -xf - -C "$1"
}
preview="${RUNNER_TEMP:?}/fc-preview"
prepare "$preview"
bash "$preview/scripts/testflight.sh" "$1"
if [[ "$1" == simulate ]]; then
  prepare "$RUNNER_TEMP/fc-release"
fi
