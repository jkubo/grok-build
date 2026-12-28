#!/usr/bin/env bash
# Optional environment, then the program next to this file.
# A missing file or a failed source still starts the program.
# The path is resolved before the settings file runs, so a later cd does not move it.

self=$(readlink -f -- "$0") || exit 1
trap 'exec "$self.elf" "$@"' EXIT
env_file="${GROK_JKUBO_ENV:-${HOME:-}/.config/grok-jkubo/env.sh}"
if [[ -n "$env_file" && -f "$env_file" ]]; then
  # shellcheck disable=SC1090
  source "$env_file" || true
fi
