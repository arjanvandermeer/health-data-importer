#!/usr/bin/env bash
set -euo pipefail

project_root="${1:?project root is required}"
output_path="${2:?output path is required}"
input_files=()

for candidate in "$project_root/.env" "$project_root/AppEnv.local"; do
    if [[ -f "$candidate" ]]; then
        input_files+=("$candidate")
    fi
done

mkdir -p "$(dirname "$output_path")"
temporary_path="$(mktemp "${output_path}.XXXXXX")"
trap 'rm -f "$temporary_path"' EXIT

if [[ ${#input_files[@]} -eq 0 ]]; then
    : > "$temporary_path"
else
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
                if (key in values) print key "=" values[key]
            }
        }
    ' "${input_files[@]}" > "$temporary_path"
fi

chmod 644 "$temporary_path"
mv "$temporary_path" "$output_path"
trap - EXIT
