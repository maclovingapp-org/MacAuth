#!/usr/bin/env bash
# Runs the MacAuthCore test suite (RFC vectors, parser, backup, repository)
# on Linux inside the official Swift container, for machines without macOS.
# On a Mac, prefer: swift test --package-path Packages/MacAuthCore
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="${SWIFT_IMAGE:-swift:6.1-noble}"
exec docker run --rm --network host \
  ${HTTPS_PROXY:+-e HTTPS_PROXY="$HTTPS_PROXY"} \
  ${SSL_CERT_FILE:+-e SSL_CERT_FILE=/certs/ca.crt -v "$SSL_CERT_FILE:/certs/ca.crt:ro"} \
  ${SSL_CERT_FILE:+-e GIT_SSL_CAINFO=/certs/ca.crt} \
  -v "$ROOT:/w" -w /w/Packages/MacAuthCore "$IMAGE" \
  bash -c 'swift test 2>&1 | grep -E "error:|✘|Test run with"'
