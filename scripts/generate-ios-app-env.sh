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
    elif [[ "$endpoint" != https://* ]]; then
        echo "OPENROUTER_ENDPOINT must use HTTPS for a release archive." >&2
        invalid=1
    elif [[ "$endpoint" == https://openrouter.ai/* ]]; then
        echo "OPENROUTER_ENDPOINT must use the Cloudflare Worker proxy, not direct OpenRouter access." >&2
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
