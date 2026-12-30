#!/usr/bin/env bash
set -euo pipefail

# Resolve repo root: three levels above tests/acceptance/parity
# BASH_SOURCE is this script's path (e.g. tests/acceptance/parity/phase2_migration_parity.sh)
source_path="${BASH_SOURCE[0]}"
script_dir="$(cd -- "$(dirname -- "$source_path")" && pwd)"
repo_root="$(cd -- "$script_dir/../../.." && pwd)"

exec bash "$repo_root/tests/migration/parity.sh"
