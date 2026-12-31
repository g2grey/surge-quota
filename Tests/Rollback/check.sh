#!/bin/bash
# Run from the project root with v1.3.0 already present locally. No fetch or checkout.
set -euo pipefail
umask 077
work="$(mktemp -d "${TMPDIR:-/tmp}/quota-rollback.XXXXXX")"
trap 'rm -rf "$work"' EXIT
export TMPDIR="$work/"
git archive refs/tags/v1.3.0 Sources/QuotaCore | tar -xf - -C "$work"
swiftc -swift-version 6 -module-cache-path "$work/modules" -o "$work/old" \
    "$work"/Sources/QuotaCore/*.swift Tests/Rollback/RoundTrip.swift
swiftc -swift-version 6 -package-name SurgeQuota -module-cache-path "$work/modules" -D CURRENT -o "$work/current" \
    Sources/QuotaCore/*.swift Tests/Rollback/RoundTrip.swift
cd "$work"
./old create
./current enable
./old rollback
./current verify
