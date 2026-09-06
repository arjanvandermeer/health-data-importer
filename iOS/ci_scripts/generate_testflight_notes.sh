#!/bin/sh
set -u

generate_testflight_notes() {
  set -e

if [ "${CI_XCODEBUILD_ACTION:-}" != "archive" ] || [ "${CI_XCODEBUILD_EXIT_CODE:-1}" != "0" ]; then
  exit 0
fi

if [ ! -d "${CI_APP_STORE_SIGNED_APP_PATH:-}" ]; then
  exit 0
fi

script_directory=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repository_root=${TESTFLIGHT_REPOSITORY_ROOT:-"$(git -C "$script_directory/../.." rev-parse --show-toplevel)"}
notes_directory=${TESTFLIGHT_NOTES_DIRECTORY:-"$script_directory/../TestFlight"}
head_commit=${CI_COMMIT:-HEAD}

if ! git -C "$repository_root" cat-file -e "$head_commit^{commit}" 2>/dev/null; then
  echo "Unable to generate TestFlight notes: CI_COMMIT is not a Git commit." >&2
  exit 1
fi

base_commit=${TESTFLIGHT_BASE_COMMIT:-}
if [ -n "$base_commit" ]; then
  if ! git -C "$repository_root" cat-file -e "$base_commit^{commit}" 2>/dev/null; then
    echo "Unable to generate TestFlight notes: TESTFLIGHT_BASE_COMMIT is not a Git commit." >&2
    exit 1
  fi
  if ! git -C "$repository_root" merge-base --is-ancestor "$base_commit" "$head_commit"; then
    echo "Unable to generate TestFlight notes: TESTFLIGHT_BASE_COMMIT is not an ancestor of CI_COMMIT." >&2
    exit 1
  fi
else
  parent_commit=$(git -C "$repository_root" rev-parse "$head_commit^" 2>/dev/null || true)
  if [ -n "$parent_commit" ] && \
     git -C "$repository_root" cat-file -e "$parent_commit^{commit}" 2>/dev/null; then
    base_commit=$parent_commit
  fi
fi

if [ -n "$base_commit" ]; then
  revision_range="$base_commit..$head_commit"
else
  revision_range=$head_commit
fi

commits=$(git -C "$repository_root" rev-list --reverse "$revision_range")
if [ -z "$commits" ]; then
  echo "Unable to generate TestFlight notes: the selected commit range is empty." >&2
  exit 1
fi

repository_url=${TESTFLIGHT_REPOSITORY_URL:-}
if [ -z "$repository_url" ]; then
  origin_url=$(git -C "$repository_root" remote get-url origin 2>/dev/null || true)
  case "$origin_url" in
    git@github.com:*) repository_url="https://github.com/${origin_url#git@github.com:}" ;;
    ssh://git@github.com/*) repository_url="https://github.com/${origin_url#ssh://git@github.com/}" ;;
    https://github.com/*) repository_url=$origin_url ;;
  esac
fi
repository_url=${repository_url%.git}
repository_url=${repository_url%/}

mkdir -p "$notes_directory"
notes_path="$notes_directory/WhatToTest.en-US.txt"
temporary_path="$notes_path.tmp.$$"
trap 'rm -f -- "$temporary_path"' EXIT HUP INT TERM

{
  if [ -n "${CI_BUILD_NUMBER:-}" ]; then
    printf 'Build %s changes to test\n\n' "$CI_BUILD_NUMBER"
  else
    printf 'Changes to test\n\n'
  fi

  for commit in $commits; do
    subject=$(git -C "$repository_root" show -s --format=%s "$commit")
    message=$(git -C "$repository_root" show -s --format=%B "$commit")
    short_commit=$(git -C "$repository_root" rev-parse --short=7 "$commit")
    pull_request=$(printf '%s\n' "$subject" | sed -n 's/.*(#\([0-9][0-9]*\))[[:space:]]*$/\1/p')
    references=$(printf '%s\n' "$message" | grep -Eo '#[0-9]+' | tr -d '#' | sort -n -u || true)

    printf -- '- %s\n' "$subject"
    for reference in $references; do
      if [ "$reference" = "$pull_request" ]; then
        continue
      fi
      if [ -n "$repository_url" ]; then
        printf '  Issue #%s: %s/issues/%s\n' "$reference" "$repository_url" "$reference"
      else
        printf '  Issue #%s\n' "$reference"
      fi
    done
    if [ -n "$pull_request" ]; then
      if [ -n "$repository_url" ]; then
        printf '  Pull request #%s: %s/pull/%s\n' "$pull_request" "$repository_url" "$pull_request"
      else
        printf '  Pull request #%s\n' "$pull_request"
      fi
    fi
    if [ -n "$repository_url" ]; then
      printf '  Commit %s: %s/commit/%s\n' "$short_commit" "$repository_url" "$commit"
    else
      printf '  Commit %s\n' "$short_commit"
    fi
  done

  printf '\nFocus testing on the changed behavior above and report regressions through the linked GitHub item.\n'
} > "$temporary_path"

mv -- "$temporary_path" "$notes_path"
trap - EXIT HUP INT TERM
echo "Generated $notes_path"
}

(
  set -e
  generate_testflight_notes
)
status=$?

if [ "$status" -ne 0 ]; then
  echo "Unable to generate TestFlight notes; continuing without build notes." >&2
fi

exit 0
