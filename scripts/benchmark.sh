#!/usr/bin/env bash
# Measures recording, GIF, rendering and stitching with synthetic frames.
# Usage: scripts/benchmark.sh [--seconds 8] [--keep folder]
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
swift run --package-path Packages/KadrajCore -c release KadrajBenchmark "$@"
