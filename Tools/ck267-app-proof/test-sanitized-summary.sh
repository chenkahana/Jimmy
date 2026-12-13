#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
check() { printf '%s\n' "$1" | jq -e -f "$here/sanitized-summary.jq"; }
check '{"passedTests":1,"failedTests":0,"skippedTests":0}' | jq -e '.passedTests==1 and .failures==[]'
check '{"passedTests":0,"failedTests":1,"skippedTests":0,"testFailures":[{"testIdentifier":"secret-do-not-print","failureText":"private value CK267_ASSERT_SWIPE_TITLE private suffix"}]}' | jq -e '.failures==["SWIPE_TITLE"] and ([.[] | tostring] | join(" ") | contains("private") | not)'
check '{"passedTests":0,"failedTests":1,"skippedTests":0,"testFailures":[{"failureText":"unknown failure"}]}' | jq -e '.failures==["UNCLASSIFIED"]'
if check '{"passedTests":"garbage","failedTests":0,"skippedTests":0}'; then exit 1; fi
