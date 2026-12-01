#!/usr/bin/env bash
# Runs the Swift-side test suites that do not depend on XCTest/swift-testing
# (this repo supports machines with only Command Line Tools installed).
#
# 1. tests/swift/pinggy_parser_regression.swift — compiled against the REAL
#    PinggyTunnelManager.swift source, so it exercises the shipping code.
# 2. tests/adversarial_m1/test_pinggy_tunnel_adversarial.swift — black-box
#    adversarial harness for streaming/lifecycle behavior.
set -e

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMPDIR_BUILD="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_BUILD"' EXIT

echo "== Building parser regression tests against real source =="
swiftc -parse-as-library -o "$TMPDIR_BUILD/pinggy_regression" \
    "$REPO_ROOT/allcode/LinkToMac-macOS/Sources/LinkToMac/PinggyTunnelManager.swift" \
    "$REPO_ROOT/tests/swift/pinggy_parser_regression.swift"

echo "== Running parser regression tests =="
"$TMPDIR_BUILD/pinggy_regression"

echo
echo "== Running adversarial tunnel harness =="
swift "$REPO_ROOT/tests/adversarial_m1/test_pinggy_tunnel_adversarial.swift"
