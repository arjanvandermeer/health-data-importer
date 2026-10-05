#!/usr/bin/env bash
set -euo pipefail

project_root="${1:?project root is required}"
output_path="${2:?output path is required}"
requirement="${3:-optional}"
input_files=()

if [[ "$requirement" != "optional" && "$requirement" != "require-hosted" ]]; then
    echo "Unsupported app environment requirement: $requirement" >&2
    exit 2
fi

for candidate in "$project_root/.env" "$project_root/AppEnv.local"; do
    if [[ -f "$candidate" ]]; then
        input_files+=("$candidate")
    fi
done

mkdir -p "$(dirname "$output_path")"

case "${ENABLE_HOSTED_MODEL-YES}" in
    YES) ;;
    NO)
        # Replace stale output as well as ignoring all configured shared credentials.
        printf 'LLM_PROVIDER=apple-foundation\n' > "$output_path"
        chmod 644 "$output_path"
        exit 0
        ;;
    *) echo "ENABLE_HOSTED_MODEL must be YES or NO." >&2; exit 2 ;;
esac

if [[ ${#input_files[@]} -eq 0 ]]; then
    input_files+=(/dev/null)
fi

awk '
        function trim(value) {
            sub(/^[[:space:]]+/, "", value)
            sub(/[[:space:]]+$/, "", value)
            return value
        }
        BEGIN {
            allowed["LLM_PROVIDER"] = 1
            allowed["OPENROUTER_ENDPOINT"] = 1
            allowed["OPENROUTER_MODEL"] = 1
            allowed["OPENROUTER_PROXY_AUTH_TOKEN"] = 1
            order[1] = "LLM_PROVIDER"
            order[2] = "OPENROUTER_ENDPOINT"
            order[3] = "OPENROUTER_MODEL"
            order[4] = "OPENROUTER_PROXY_AUTH_TOKEN"
        }
        {
            line = trim($0)
            if (line == "" || substr(line, 1, 1) == "#") next
            sub(/^export[[:space:]]+/, "", line)
            separator = index(line, "=")
            if (separator == 0) next
            key = trim(substr(line, 1, separator - 1))
            if (!(key in allowed)) next
            values[key] = trim(substr(line, separator + 1))
        }
        END {
            for (i = 1; i <= 4; i++) {
                key = order[i]
                environmentValue = trim(ENVIRON[key])
                if (environmentValue != "") values[key] = environmentValue
                if (key in values) print key "=" values[key]
            }
        }
    ' "${input_files[@]}" > "$output_path"

chmod 644 "$output_path"

if [[ "$requirement" == "require-hosted" ]]; then
    endpoint="$(awk -F= '$1 == "OPENROUTER_ENDPOINT" { print substr($0, index($0, "=") + 1) }' "$output_path")"
    proxy_auth_token="$(awk -F= '$1 == "OPENROUTER_PROXY_AUTH_TOKEN" { print substr($0, index($0, "=") + 1) }' "$output_path")"
    invalid=0

    if [[ -z "$endpoint" ]]; then
        echo "OPENROUTER_ENDPOINT is required for a release archive." >&2
        invalid=1
    elif ! python3 - "$endpoint" <<'PYTHON'
import ipaddress
import re
import sys
from urllib.parse import urlsplit

# Parse without contacting the endpoint. Never include input in diagnostics.
endpoint = sys.argv[1]
try:
    if any(character.isspace() or ord(character) < 32 for character in endpoint):
        raise ValueError()
    if not endpoint.startswith("https://") or any(character in endpoint for character in "\\?#"):
        raise ValueError()
    parsed = urlsplit(endpoint)
    host = parsed.hostname
    if not host or parsed.username is not None or parsed.password is not None:
        raise ValueError()
    if parsed.netloc.endswith(":") or (parsed.port is not None and not 1 <= parsed.port <= 65535):
        raise ValueError()
    host = host.lower()
    host = host[:-1] if host.endswith(".") else host
    if host == "openrouter.ai":
        print("OPENROUTER_ENDPOINT must use the Cloudflare Worker proxy, not direct OpenRouter access.", file=sys.stderr)
        sys.exit(1)
    try:
        ipaddress.ip_address(host)
    except ValueError:
        if len(host) > 253 or not all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label) for label in host.split(".")):
            raise ValueError()
    if parsed.path != "/v1/chat/completions":
        raise ValueError()
except ValueError:
    print("OPENROUTER_ENDPOINT must be a valid HTTPS proxy URL ending in /v1/chat/completions, without credentials, query, or fragment.", file=sys.stderr)
    sys.exit(1)
PYTHON
    then
        invalid=1
    fi

    if [[ -z "$proxy_auth_token" ]]; then
        echo "OPENROUTER_PROXY_AUTH_TOKEN is required for a release archive." >&2
        invalid=1
    elif (( ${#proxy_auth_token} < 32 )); then
        echo "OPENROUTER_PROXY_AUTH_TOKEN must contain at least 32 characters." >&2
        invalid=1
    fi

    if (( invalid != 0 )); then
        exit 1
    fi
fi
