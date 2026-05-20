#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

assert_file() {
    local path="$1"
    [[ -f "${repo_root}/${path}" ]] || fail "missing ${path}"
}

assert_contains() {
    local path="$1"
    local pattern="$2"
    grep -Eq "$pattern" "${repo_root}/${path}" || fail "${path} does not contain ${pattern}"
}

assert_file Makefile
assert_file README.md
assert_file config/real-snaps.tsv
assert_file patches/001-snapd-fakestore-ignore-fetch-assertions.patch
assert_file patches/002-snapd-fakestore-filter-action-snaps.patch
assert_file scripts/fakestore-harness.sh

bash -n "${repo_root}/scripts/fakestore-harness.sh"

for target in setup build-fakestore configure-client build-canary seed-real-snaps publish-snap inject-a install-a inject-b refresh-b inject-c refresh-c evidence destroy all; do
    assert_contains Makefile "^${target}:"
done

assert_contains config/real-snaps.tsv '^cinder-volume[[:space:]]+100[[:space:]]+2026\.1/edge'
assert_contains config/real-snaps.tsv '^openstack-hypervisor[[:space:]]+605[[:space:]]+2026\.1/edge'
assert_contains scripts/fakestore-harness.sh 'REAL_SNAPS_MANIFEST'
assert_contains scripts/fakestore-harness.sh 'PUBLISH_SNAP_PATH'
assert_contains scripts/fakestore-harness.sh 'seed_real_snaps'
assert_contains scripts/fakestore-harness.sh 'publish_snap'
assert_contains scripts/fakestore-harness.sh 'configure-client'
assert_contains scripts/fakestore-harness.sh 'lxc file push.*publish_snap_path'
assert_contains scripts/fakestore-harness.sh 'snap download --revision'
assert_contains scripts/fakestore-harness.sh 'STORE_URL.*http://'
assert_contains scripts/fakestore-harness.sh 'SNAPPY_FORCE_API_URL=\$\{STORE_URL\}'
assert_contains scripts/fakestore-harness.sh 'new-snap-declaration'
assert_contains scripts/fakestore-harness.sh 'new-snap-revision'
assert_contains scripts/fakestore-harness.sh 'snap refresh --list'
assert_contains scripts/fakestore-harness.sh 'SNAP_NAME=.*fakestore-canary'
assert_contains scripts/fakestore-harness.sh 'snap refresh "\$\{SNAP_NAME\}"'
assert_contains scripts/fakestore-harness.sh 'snap install "\$\{SNAP_NAME\}"'
assert_contains scripts/fakestore-harness.sh 'git apply /root/fakestore-patches/\*\.patch'
assert_contains scripts/fakestore-harness.sh 'snap-fakestore-client'
assert_contains scripts/fakestore-harness.sh 'snap-fakestore'

assert_contains README.md 'make all'
assert_contains README.md 'snap-fakestore'
assert_contains README.md 'snap-fakestore-client'
assert_contains README.md 'artifacts/'
