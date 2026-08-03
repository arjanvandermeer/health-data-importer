#!/usr/bin/env bash
set -euo pipefail

patterns='sk-or-v1-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----'
matches="$(git grep -IlE "$patterns" -- \
  ':!*.example' \
  ':!Tests/**' \
  ':!README.md' \
  ':!scripts/credential-scan.sh' || true)"

if [[ -n "$matches" ]]; then
  echo "Credential scan failed. Potential secrets found in tracked files:"
  echo "$matches"
  exit 1
fi

echo "Credential scan passed."
