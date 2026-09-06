#!/bin/sh
set +x
set -eu

script_directory=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sh "$script_directory/generate_testflight_notes.sh"
sh "$script_directory/upload_sentry_dsyms.sh"
