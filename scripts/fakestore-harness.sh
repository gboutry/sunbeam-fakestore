#!/usr/bin/env bash
set -euo pipefail

STORE_INSTANCE="${STORE_INSTANCE:-snap-fakestore}"
CLIENT_INSTANCE="${CLIENT_INSTANCE:-snap-fakestore-client}"
IMAGE="${IMAGE:-ubuntu:24.04}"
FAKESTORE_DIR="${FAKESTORE_DIR:-/srv/fakestore}"
SNAPD_DIR="${SNAPD_DIR:-/root/snapd}"
STORE_PORT="${STORE_PORT:-11028}"
SNAP_NAME="${SNAP_NAME:-fakestore-canary}"
SNAP_ID="${SNAP_ID:-fakestore-canary-id}"
CHANNEL="${CHANNEL:-latest/stable}"
SNAP_REVISION="${SNAP_REVISION:-}"
PUBLISH_SNAP_PATH="${PUBLISH_SNAP_PATH:-${SNAP_PATH:-}}"
STATE_FILE="${STATE_FILE:-.fakestore-harness.env}"
ARTIFACTS_ROOT="${ARTIFACTS_ROOT:-artifacts}"
REAL_SNAPS_MANIFEST="${REAL_SNAPS_MANIFEST:-config/real-snaps.tsv}"
ENV_STORE_INSTANCE="${STORE_INSTANCE}"
ENV_CLIENT_INSTANCE="${CLIENT_INSTANCE}"
ENV_IMAGE="${IMAGE}"
ENV_FAKESTORE_DIR="${FAKESTORE_DIR}"
ENV_SNAPD_DIR="${SNAPD_DIR}"
ENV_STORE_PORT="${STORE_PORT}"
ENV_SNAP_NAME="${SNAP_NAME}"
ENV_SNAP_ID="${SNAP_ID}"
ENV_CHANNEL="${CHANNEL}"
ENV_REAL_SNAPS_MANIFEST="${REAL_SNAPS_MANIFEST}"

log() {
    printf '[%(%Y-%m-%dT%H:%M:%S%z)T] %s\n' -1 "$*"
}

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<EOF
Usage: $0 <command>

Commands:
  setup            Create LXD container and VM, wait for cloud-init, capture LXD state.
  build-fakestore  Build upstream snapd fakestore in ${STORE_INSTANCE}.
  configure-client Configure ${CLIENT_INSTANCE} snapd to use ${STORE_INSTANCE}.
  build-canary     Build canary snap revisions A, B, and C in ${STORE_INSTANCE}.
  seed-real-snaps  Download and seed real snaps listed in ${REAL_SNAPS_MANIFEST}.
  publish-snap     Publish PUBLISH_SNAP_PATH/SNAP_PATH into fakestore.
  inject-a         Inject canary revision 1 / marker A into fakestore.
  install-a        Configure client snapd and install revision A from fakestore.
  inject-b         Inject canary revision 2 / marker B into fakestore.
  refresh-b        Refresh client from revision A to B.
  inject-c         Inject canary revision 3 / marker C into fakestore.
  refresh-c        Refresh client from revision B to C.
  evidence         Capture final evidence and write report.
  destroy          Delete ${STORE_INSTANCE} and ${CLIENT_INSTANCE}.
  all              Run setup through evidence.
EOF
}

quote() {
    printf '%q' "$1"
}

init_state() {
    mkdir -p "${ARTIFACTS_ROOT}"
    local run_id
    run_id="$(date -u +%Y%m%dT%H%M%SZ)"
    ARTIFACT_DIR="${ARTIFACTS_ROOT}/${run_id}"
    mkdir -p "${ARTIFACT_DIR}"
    rm -f "${ARTIFACTS_ROOT}/current"
    ln -s "${run_id}" "${ARTIFACTS_ROOT}/current"
    {
        printf 'ARTIFACT_DIR=%q\n' "${ARTIFACT_DIR}"
        printf 'STORE_INSTANCE=%q\n' "${STORE_INSTANCE}"
        printf 'CLIENT_INSTANCE=%q\n' "${CLIENT_INSTANCE}"
        printf 'IMAGE=%q\n' "${IMAGE}"
        printf 'FAKESTORE_DIR=%q\n' "${FAKESTORE_DIR}"
        printf 'SNAPD_DIR=%q\n' "${SNAPD_DIR}"
        printf 'STORE_PORT=%q\n' "${STORE_PORT}"
        printf 'SNAP_NAME=%q\n' "${SNAP_NAME}"
        printf 'SNAP_ID=%q\n' "${SNAP_ID}"
        printf 'CHANNEL=%q\n' "${CHANNEL}"
        printf 'REAL_SNAPS_MANIFEST=%q\n' "${REAL_SNAPS_MANIFEST}"
    } > "${STATE_FILE}"
}

load_state() {
    if [[ -f "${STATE_FILE}" ]]; then
        # shellcheck disable=SC1090
        source "${STATE_FILE}"
    fi
    restore_runtime_overrides
    mkdir -p "${ARTIFACT_DIR:-${ARTIFACTS_ROOT}/adhoc}"
    ARTIFACT_DIR="${ARTIFACT_DIR:-${ARTIFACTS_ROOT}/adhoc}"
}

restore_runtime_overrides() {
    STORE_INSTANCE="${ENV_STORE_INSTANCE}"
    CLIENT_INSTANCE="${ENV_CLIENT_INSTANCE}"
    IMAGE="${ENV_IMAGE}"
    FAKESTORE_DIR="${ENV_FAKESTORE_DIR}"
    SNAPD_DIR="${ENV_SNAPD_DIR}"
    STORE_PORT="${ENV_STORE_PORT}"
    SNAP_NAME="${ENV_SNAP_NAME}"
    SNAP_ID="${ENV_SNAP_ID}"
    CHANNEL="${ENV_CHANNEL}"
    REAL_SNAPS_MANIFEST="${ENV_REAL_SNAPS_MANIFEST}"
}

save_state_var() {
    local key="$1"
    local value="$2"
    if grep -q "^${key}=" "${STATE_FILE}"; then
        sed -i "s|^${key}=.*|${key}=$(quote "${value}")|" "${STATE_FILE}"
    else
        printf '%s=%q\n' "${key}" "${value}" >> "${STATE_FILE}"
    fi
    # shellcheck disable=SC1090
    source "${STATE_FILE}"
    restore_runtime_overrides
}

capture_host() {
    local name="$1"
    shift
    log "capture host: $*"
    {
        printf '$'
        printf ' %q' "$@"
        printf '\n'
        "$@"
    } > "${ARTIFACT_DIR}/${name}.log" 2>&1
}

run_host() {
    log "host: $*"
    "$@"
}

capture_lxc() {
    local name="$1"
    local instance="$2"
    shift 2
    log "capture ${instance}: $*"
    {
        printf '$ lxc exec %q --' "${instance}"
        printf ' %q' "$@"
        printf '\n'
        lxc exec "${instance}" -- "$@"
    } > "${ARTIFACT_DIR}/${name}.log" 2>&1
}

exec_lxc() {
    local instance="$1"
    shift
    if [[ "${1:-}" == "--" ]]; then
        shift
    fi
    log "${instance}: $*"
    lxc exec "${instance}" -- "$@"
}

file_push() {
    local src="$1"
    local dest="$2"
    log "lxc file push ${src} ${dest}"
    lxc file push "${src}" "${dest}"
}

file_pull() {
    local src="$1"
    local dest="$2"
    log "lxc file pull ${src} ${dest}"
    lxc file pull "${src}" "${dest}"
}

instance_exists() {
    local instance="$1"
    lxc info "${instance}" >/dev/null 2>&1
}

wait_cloud_init() {
    local instance="$1"
    log "waiting for cloud-init in ${instance}"
    exec_lxc "${instance}" -- bash -lc 'cloud-init status --wait || true'
}

instance_ipv4() {
    local instance="$1"
    lxc list "name=${instance}" --format csv -c 4 | tr ' ' '\n' | grep -m1 -E '^[0-9]+(\.[0-9]+){3}$'
}

setup() {
    init_state
    capture_host lxc-version lxc version
    capture_host lxc-network-list lxc network list
    capture_host lxc-storage-list lxc storage list
    capture_host lxc-profile-default lxc profile show default

    if ! instance_exists "${STORE_INSTANCE}"; then
        run_host lxc launch "${IMAGE}" "${STORE_INSTANCE}"
    fi
    if ! instance_exists "${CLIENT_INSTANCE}"; then
        run_host lxc launch "${IMAGE}" "${CLIENT_INSTANCE}" --vm
    fi

    wait_cloud_init "${STORE_INSTANCE}"
    wait_cloud_init "${CLIENT_INSTANCE}"
    capture_host lxc-list lxc list "${STORE_INSTANCE}" "${CLIENT_INSTANCE}"

    local store_ip
    store_ip="$(instance_ipv4 "${STORE_INSTANCE}")"
    [[ -n "${store_ip}" ]] || die "could not determine IPv4 for ${STORE_INSTANCE}"
    save_state_var STORE_IP "${store_ip}"
    save_state_var STORE_URL "http://${store_ip}:${STORE_PORT}"
}

build_fakestore() {
    load_state
    exec_lxc "${STORE_INSTANCE}" -- mkdir -p /root/fakestore-patches
    for patch in patches/*.patch; do
        file_push "${patch}" "${STORE_INSTANCE}/root/fakestore-patches/$(basename "${patch}")"
    done
    exec_lxc "${STORE_INSTANCE}" -- bash -lc '
        export DEBIAN_FRONTEND=noninteractive
        apt-get update
        apt-get install -y git golang-go make build-essential squashfs-tools snapd jq curl ca-certificates
        if [ ! -d /root/snapd/.git ]; then
            git clone https://github.com/canonical/snapd.git /root/snapd
        fi
        cd /root/snapd
        git fetch --depth=1 origin HEAD
        git checkout -q FETCH_HEAD
        git apply /root/fakestore-patches/*.patch
        go install ./tests/lib/fakestore/cmd/fakestore
        install -m 0755 /root/go/bin/fakestore /usr/local/bin/fakestore
        rm -rf /srv/fakestore
        mkdir -p /srv/fakestore/asserts /srv/fakestore/channels
        cp -f /root/snapd/tests/lib/assertions/testrootorg-store.account-key /srv/fakestore/asserts/
        cp -f /root/snapd/tests/lib/assertions/developer1.account /srv/fakestore/asserts/
        cp -f /root/snapd/tests/lib/assertions/developer1.account-key /srv/fakestore/asserts/
    '
    local commit
    commit="$(lxc exec "${STORE_INSTANCE}" -- git -C "${SNAPD_DIR}" rev-parse HEAD)"
    save_state_var SNAPD_COMMIT "${commit}"
    capture_lxc snapd-commit "${STORE_INSTANCE}" git -C "${SNAPD_DIR}" rev-parse HEAD
    capture_lxc fakestore-help "${STORE_INSTANCE}" bash -lc 'fakestore -h || true'
    capture_lxc fakestore-run-help "${STORE_INSTANCE}" bash -lc 'fakestore run -h || true'
    capture_lxc fakestore-new-snap-revision-help "${STORE_INSTANCE}" bash -lc 'fakestore new-snap-revision -h || true'
    start_fakestore
}

start_fakestore() {
    load_state
    [[ -n "${STORE_IP:-}" ]] || die "STORE_IP missing; run setup first"
    exec_lxc "${STORE_INSTANCE}" -- bash -lc "cat >/etc/systemd/system/fakestore.service <<EOF
[Unit]
Description=snapd fakestore
After=network-online.target

[Service]
Environment=SNAPD_DEBUG=1
Environment=SNAPD_DEBUG_HTTP=7
Environment=SNAPPY_TESTING=1
ExecStart=/usr/local/bin/fakestore run --dir ${FAKESTORE_DIR} --addr ${STORE_IP}:${STORE_PORT} --assert-fallback
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now fakestore.service
"
    capture_lxc fakestore-status "${STORE_INSTANCE}" systemctl status fakestore --no-pager
    capture_lxc fakestore-root-curl "${STORE_INSTANCE}" curl -i --max-time 5 "${STORE_URL}/"
}

build_canary() {
    load_state
    exec_lxc "${STORE_INSTANCE}" -- bash -lc '
        set -euo pipefail
        mkdir -p /root/canary/out
        build_one() {
            marker="$1"
            rev="$2"
            ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
            root="/root/canary/build/${rev}"
            rm -rf "${root}"
            mkdir -p "${root}/meta" "${root}/bin"
            cat > "${root}/meta/snap.yaml" <<EOF
name: fakestore-canary
version: 1.0-${marker}
summary: fakestore refresh canary
description: fakestore refresh canary
base: core24
confinement: strict
grade: devel
apps:
  fakestore-canary:
    command: bin/fakestore-canary
EOF
            cat > "${root}/bin/fakestore-canary" <<EOF
#!/bin/sh
echo "name=fakestore-canary"
echo "marker=${marker}"
echo "intended-revision=${rev}"
echo "build-timestamp=${ts}"
EOF
            chmod +x "${root}/bin/fakestore-canary"
            snap pack --filename "/root/canary/out/fakestore-canary_${rev}.snap" "${root}"
        }
        build_one A 1
        build_one B 2
        build_one C 3
        ls -l /root/canary/out
    '
    capture_lxc canary-snaps "${STORE_INSTANCE}" ls -l /root/canary/out
}

manifest_remote_path() {
    printf '/root/real-snaps/%s\n' "$(basename "${REAL_SNAPS_MANIFEST}")"
}

seed_real_snaps() {
    load_state
    [[ -f "${REAL_SNAPS_MANIFEST}" ]] || die "missing real snaps manifest: ${REAL_SNAPS_MANIFEST}"

    local remote_manifest
    remote_manifest="$(manifest_remote_path)"
    exec_lxc "${STORE_INSTANCE}" -- mkdir -p /root/real-snaps
    file_push "${REAL_SNAPS_MANIFEST}" "${STORE_INSTANCE}${remote_manifest}"

    exec_lxc "${STORE_INSTANCE}" -- bash -lc "
        set -euo pipefail
        mkdir -p ${FAKESTORE_DIR}/asserts ${FAKESTORE_DIR}/channels /root/real-snaps/downloads /root/real-snaps/assertions
        while IFS=\$'\t ' read -r name revision channel flags; do
            case \"\${name:-}\" in
                ''|'#'*) continue ;;
            esac
            if [ -z \"\${revision:-}\" ] || [ -z \"\${channel:-}\" ]; then
                echo \"invalid manifest line for \${name}: revision and channel are required\" >&2
                exit 1
            fi
            basename=\"\${name}_\${revision}\"
            snap_path=\"/root/real-snaps/downloads/\${basename}.snap\"
            assert_path=\"/root/real-snaps/downloads/\${basename}.assert\"
            if [ ! -f \"\${snap_path}\" ] || [ ! -f \"\${assert_path}\" ]; then
                snap download --revision=\"\${revision}\" --basename=\"\${basename}\" --target-directory=/root/real-snaps/downloads \"\${name}\" >&2
            fi
            cp -av \"\${snap_path}\" ${FAKESTORE_DIR}/ >&2
            rm -f ${FAKESTORE_DIR}/asserts/\"\${basename}\".assert ${FAKESTORE_DIR}/asserts/real-\"\${basename}\"-*.assert
            snap_id=\$(sed -n 's/^snap-id: //p' \"\${assert_path}\" | head -n1)
            if [ -z \"\${snap_id}\" ]; then
                echo \"could not extract snap-id for \${name} from \${assert_path}\" >&2
                exit 1
            fi
            cat >\"/root/real-snaps/assertions/\${basename}-decl.json\" <<EOF
{
  \"type\": \"snap-declaration\",
  \"snap-id\": \"\${snap_id}\",
  \"publisher-id\": \"developer1\",
  \"snap-name\": \"\${name}\"
}
EOF
            cat >\"/root/real-snaps/assertions/\${basename}-rev.json\" <<EOF
{
  \"type\": \"snap-revision\",
  \"snap-id\": \"\${snap_id}\",
  \"snap-revision\": \"\${revision}\"
}
EOF
            fakestore new-snap-declaration --dir ${FAKESTORE_DIR} \"\${snap_path}\" --snap-decl-json \"/root/real-snaps/assertions/\${basename}-decl.json\" >&2
            fakestore new-snap-revision --dir ${FAKESTORE_DIR} \"\${snap_path}\" --snap-rev-json \"/root/real-snaps/assertions/\${basename}-rev.json\" >&2
            digest=\$(snap info --verbose \"\${snap_path}\" | sed '/^sha3-384: */{;s///;q;};d')
            printf '%s\n' \"\${channel}\" > ${FAKESTORE_DIR}/channels/\"\${digest}\"
            printf '%s\t%s\t%s\t%s\n' \"\${name}\" \"\${revision}\" \"\${channel}\" \"\${digest}\"
        done < \"${remote_manifest}\" | tee /root/real-snaps/seeded.tsv
    "
    capture_lxc real-snaps-seeded "${STORE_INSTANCE}" cat /root/real-snaps/seeded.tsv
    capture_lxc real-snaps-fakestore-state "${STORE_INSTANCE}" bash -lc "find ${FAKESTORE_DIR} -maxdepth 2 -type f | sort"
    verify_real_snaps
}

verify_real_snaps() {
    load_state
    local remote_manifest
    remote_manifest="$(manifest_remote_path)"
    exec_lxc "${STORE_INSTANCE}" -- bash -lc "
        set -euo pipefail
        while IFS=\$'\t ' read -r name revision channel flags; do
            case \"\${name:-}\" in
                ''|'#'*) continue ;;
            esac
            payload=\$(jq -n \
                --arg name \"\${name}\" \
                --arg channel \"\${channel}\" \
                '{actions:[{action:\"install\", \"instance-key\":\"verify\", name:\$name, channel:\$channel}], fields:[\"name\",\"snap-id\",\"revision\",\"version\",\"download\"]}')
            curl -fsS -H 'Content-Type: application/json' -d \"\${payload}\" ${STORE_URL}/v2/snaps/refresh \
                | jq -er --arg name \"\${name}\" --argjson revision \"\${revision}\" '.results[0].snap | select(.name == \$name and .revision == \$revision) | [.name, .revision, .download.url] | @tsv'
        done < \"${remote_manifest}\"
    " > "${ARTIFACT_DIR}/real-snaps-verify.log" 2>&1
}

write_assertion_json() {
    local rev="$1"
    exec_lxc "${STORE_INSTANCE}" -- bash -lc "mkdir -p /root/canary/assertions
cat >/root/canary/assertions/snap-decl.json <<EOF
{
  \"type\": \"snap-declaration\",
  \"snap-id\": \"${SNAP_ID}\",
  \"publisher-id\": \"developer1\",
  \"snap-name\": \"${SNAP_NAME}\"
}
EOF
cat >/root/canary/assertions/snap-rev-${rev}.json <<EOF
{
  \"type\": \"snap-revision\",
  \"snap-id\": \"${SNAP_ID}\",
  \"snap-revision\": \"${rev}\"
}
EOF"
}

inject_revision() {
    local rev="$1"
    local marker="$2"
    load_state
    write_assertion_json "${rev}"
    exec_lxc "${STORE_INSTANCE}" -- bash -lc "
        set -euo pipefail
        mkdir -p ${FAKESTORE_DIR}/asserts ${FAKESTORE_DIR}/channels
        rm -f ${FAKESTORE_DIR}/${SNAP_NAME}_*.snap
        snap_path=/root/canary/out/${SNAP_NAME}_${rev}.snap
        fakestore new-snap-declaration --dir ${FAKESTORE_DIR} \"\${snap_path}\" --snap-decl-json /root/canary/assertions/snap-decl.json
        fakestore new-snap-revision --dir ${FAKESTORE_DIR} \"\${snap_path}\" --snap-rev-json /root/canary/assertions/snap-rev-${rev}.json
        cp -av \"\${snap_path}\" ${FAKESTORE_DIR}/
        digest=\$(snap info --verbose \"\${snap_path}\" | sed '/^sha3-384: */{;s///;q;};d')
        printf '%s\n' ${CHANNEL} > ${FAKESTORE_DIR}/channels/\"\${digest}\"
        find ${FAKESTORE_DIR} -maxdepth 2 -type f | sort
    "
    capture_lxc "fakestore-state-rev-${rev}-${marker}" "${STORE_INSTANCE}" find "${FAKESTORE_DIR}" -maxdepth 2 -type f
    capture_lxc "fakestore-assertions-rev-${rev}-${marker}" "${STORE_INSTANCE}" bash -lc "for f in ${FAKESTORE_DIR}/asserts/*; do echo ===\$f===; sed -n '1,40p' \"\$f\"; done"
}

prepare_client() {
    load_state
    [[ -n "${STORE_URL:-}" ]] || die "STORE_URL missing; run setup first"
    exec_lxc "${CLIENT_INSTANCE}" -- bash -lc '
        export DEBIAN_FRONTEND=noninteractive
        apt-get update
        apt-get install -y snapd git golang-go build-essential squashfs-tools jq curl ca-certificates
        rm -f /etc/systemd/system/snapd.service.d/fakestore.conf
        systemctl daemon-reload
        systemctl enable --now snapd.socket
        systemctl restart snapd.socket
        systemctl restart snapd.service || true
        snap remove --purge fakestore-canary || true
    '
    capture_lxc client-snap-version-before "${CLIENT_INSTANCE}" snap version
    exec_lxc "${CLIENT_INSTANCE}" -- bash -lc '
        snap list snapd >/dev/null 2>&1 || snap install snapd
        snap list core24 >/dev/null 2>&1 || snap install core24
    '
    seed_bootstrap_snap snapd
    seed_bootstrap_snap core24

    for assertion in testrootorg-store.account-key developer1.account developer1.account-key; do
        file_pull "${STORE_INSTANCE}${SNAPD_DIR}/tests/lib/assertions/${assertion}" "${ARTIFACT_DIR}/${assertion}"
        file_push "${ARTIFACT_DIR}/${assertion}" "${CLIENT_INSTANCE}/root/${assertion}"
    done

    if lxc exec "${CLIENT_INSTANCE}" -- bash -lc 'snap ack /root/testrootorg-store.account-key && snap ack /root/developer1.account && snap ack /root/developer1.account-key' > "${ARTIFACT_DIR}/client-ack-test-key-distro.log" 2>&1; then
        save_state_var TEST_KEY_SNAPD_REQUIRED "false"
    else
        save_state_var TEST_KEY_SNAPD_REQUIRED "true"
        build_test_key_snapd
        capture_lxc client-ack-test-key-after-testkey-snapd "${CLIENT_INSTANCE}" bash -lc 'snap ack /root/testrootorg-store.account-key && snap ack /root/developer1.account && snap ack /root/developer1.account-key'
    fi

    exec_lxc "${CLIENT_INSTANCE}" -- bash -lc "mkdir -p /etc/systemd/system/snapd.service.d
cat >/etc/systemd/system/snapd.service.d/fakestore.conf <<EOF
[Service]
Environment=SNAPD_DEBUG=1 SNAPD_DEBUG_HTTP=7 SNAPPY_TESTING=1 SNAPPY_FORCE_API_URL=${STORE_URL}
EOF
systemctl daemon-reload
systemctl restart snapd.socket
systemctl restart snapd.service || true
"
    capture_lxc client-snapd-dropin "${CLIENT_INSTANCE}" cat /etc/systemd/system/snapd.service.d/fakestore.conf
    capture_lxc client-snap-version-after "${CLIENT_INSTANCE}" snap version
}

seed_bootstrap_snap() {
    local snap_name="$1"
    load_state
    local snap_id revision local_snap
    snap_id="$(lxc exec "${CLIENT_INSTANCE}" -- bash -lc "snap info ${snap_name} | awk '/^snap-id:/ {print \$2; exit}'")"
    revision="$(lxc exec "${CLIENT_INSTANCE}" -- bash -lc "snap list ${snap_name} | awk 'NR==2 {print \$3}'")"
    [[ -n "${snap_id}" && -n "${revision}" ]] || die "could not determine snap-id/revision for ${snap_name}"
    local_snap="${ARTIFACT_DIR}/${snap_name}_${revision}.snap"

    file_pull "${CLIENT_INSTANCE}/var/lib/snapd/snaps/${snap_name}_${revision}.snap" "${local_snap}"
    exec_lxc "${STORE_INSTANCE}" -- mkdir -p /root/bootstrap-snaps
    file_push "${local_snap}" "${STORE_INSTANCE}/root/bootstrap-snaps/${snap_name}_${revision}.snap"

    exec_lxc "${STORE_INSTANCE}" -- bash -lc "
        set -euo pipefail
        mkdir -p /root/bootstrap-snaps ${FAKESTORE_DIR}/asserts ${FAKESTORE_DIR}/channels
        snap_path=/root/bootstrap-snaps/${snap_name}_${revision}.snap
        cat >/root/bootstrap-snaps/${snap_name}-decl.json <<EOF
{
  \"type\": \"snap-declaration\",
  \"snap-id\": \"${snap_id}\",
  \"publisher-id\": \"developer1\",
  \"snap-name\": \"${snap_name}\"
}
EOF
        cat >/root/bootstrap-snaps/${snap_name}-rev.json <<EOF
{
  \"type\": \"snap-revision\",
  \"snap-id\": \"${snap_id}\",
  \"snap-revision\": \"${revision}\"
}
EOF
        fakestore new-snap-declaration --dir ${FAKESTORE_DIR} \"\${snap_path}\" --snap-decl-json /root/bootstrap-snaps/${snap_name}-decl.json
        fakestore new-snap-revision --dir ${FAKESTORE_DIR} \"\${snap_path}\" --snap-rev-json /root/bootstrap-snaps/${snap_name}-rev.json
        cp -av \"\${snap_path}\" ${FAKESTORE_DIR}/
        digest=\$(snap info --verbose \"\${snap_path}\" | sed '/^sha3-384: */{;s///;q;};d')
        printf '%s\n' ${CHANNEL} > ${FAKESTORE_DIR}/channels/\"\${digest}\"
    "
    capture_lxc "seed-${snap_name}" "${STORE_INSTANCE}" bash -lc "ls -l ${FAKESTORE_DIR}/${snap_name}_${revision}.snap && grep -R \"snap-name: ${snap_name}\" -n ${FAKESTORE_DIR}/asserts || true"
}

publish_snap() {
    local publish_snap_path="${PUBLISH_SNAP_PATH}"
    local publish_name="${SNAP_NAME}"
    local publish_id="${SNAP_ID}"
    local publish_revision="${SNAP_REVISION}"
    local publish_channel="${CHANNEL}"

    load_state
    [[ -n "${publish_snap_path}" ]] || die "PUBLISH_SNAP_PATH or SNAP_PATH is required"
    [[ -f "${publish_snap_path}" ]] || die "snap file does not exist: ${publish_snap_path}"
    [[ -n "${publish_name}" ]] || die "SNAP_NAME is required"
    [[ -n "${publish_revision}" ]] || die "SNAP_REVISION is required"
    [[ -n "${publish_id}" ]] || die "SNAP_ID is required"
    if [[ "${publish_name}" != "fakestore-canary" && "${publish_id}" == "fakestore-canary-id" ]]; then
        die "SNAP_ID must be set for ${publish_name}"
    fi
    [[ -n "${publish_channel}" ]] || die "CHANNEL is required"

    local remote_dir="/root/published-snaps"
    local remote_snap="${remote_dir}/${publish_name}_${publish_revision}.snap"
    exec_lxc "${STORE_INSTANCE}" -- mkdir -p "${remote_dir}"
    log "lxc file push ${publish_snap_path} ${STORE_INSTANCE}${remote_snap}"
    lxc file push "${publish_snap_path}" "${STORE_INSTANCE}${remote_snap}"

    exec_lxc "${STORE_INSTANCE}" -- bash -lc "
        set -euo pipefail
        mkdir -p ${FAKESTORE_DIR}/asserts ${FAKESTORE_DIR}/channels ${remote_dir}/assertions
        snap_path=${remote_snap}
        cat >${remote_dir}/assertions/${publish_name}-decl.json <<EOF
{
  \"type\": \"snap-declaration\",
  \"snap-id\": \"${publish_id}\",
  \"publisher-id\": \"developer1\",
  \"snap-name\": \"${publish_name}\"
}
EOF
        cat >${remote_dir}/assertions/${publish_name}-rev.json <<EOF
{
  \"type\": \"snap-revision\",
  \"snap-id\": \"${publish_id}\",
  \"snap-revision\": \"${publish_revision}\"
}
EOF
        rm -f ${FAKESTORE_DIR}/${publish_name}_*.snap
        fakestore new-snap-declaration --dir ${FAKESTORE_DIR} \"\${snap_path}\" --snap-decl-json ${remote_dir}/assertions/${publish_name}-decl.json
        fakestore new-snap-revision --dir ${FAKESTORE_DIR} \"\${snap_path}\" --snap-rev-json ${remote_dir}/assertions/${publish_name}-rev.json
        cp -av \"\${snap_path}\" ${FAKESTORE_DIR}/
        digest=\$(snap info --verbose \"\${snap_path}\" | sed '/^sha3-384: */{;s///;q;};d')
        printf '%s\n' ${publish_channel} > ${FAKESTORE_DIR}/channels/\"\${digest}\"
        printf '%s\t%s\t%s\t%s\n' ${publish_name} ${publish_revision} ${publish_channel} \"\${digest}\" > ${remote_dir}/${publish_name}-published.tsv
    "
    capture_lxc "publish-${publish_name}" "${STORE_INSTANCE}" bash -lc "cat ${remote_dir}/${publish_name}-published.tsv && ls -l ${FAKESTORE_DIR}/${publish_name}_${publish_revision}.snap && grep -R \"snap-name: ${publish_name}\" -n ${FAKESTORE_DIR}/asserts || true"
}

build_test_key_snapd() {
    load_state
    exec_lxc "${CLIENT_INSTANCE}" -- bash -lc "
        set -euo pipefail
        if [ ! -d ${SNAPD_DIR}/.git ]; then
            git clone https://github.com/canonical/snapd.git ${SNAPD_DIR}
        fi
        cd ${SNAPD_DIR}
        git fetch --depth=1 origin HEAD
        git checkout -q FETCH_HEAD
        systemctl stop snapd.service snapd.socket || true
        cp -a /usr/lib/snapd/snapd /usr/lib/snapd/snapd.dist
        go build -tags withtestkeys -o /usr/lib/snapd/snapd ./cmd/snapd
        systemctl daemon-reload
        systemctl start snapd.socket
        systemctl start snapd.service || true
    "
    local commit
    commit="$(lxc exec "${CLIENT_INSTANCE}" -- git -C "${SNAPD_DIR}" rev-parse HEAD)"
    save_state_var CLIENT_SNAPD_COMMIT "${commit}"
}

install_a() {
    load_state
    prepare_client
    capture_lxc install-a "${CLIENT_INSTANCE}" snap install "${SNAP_NAME}" "--channel=${CHANNEL}"
    capture_client_snap_state A install
}

refresh_revision() {
    local marker="$1"
    load_state
    capture_lxc "refresh-list-${marker}" "${CLIENT_INSTANCE}" snap refresh --list
    if ! grep -q "${SNAP_NAME}" "${ARTIFACT_DIR}/refresh-list-${marker}.log"; then
        die "snap refresh --list did not mention ${SNAP_NAME} for marker ${marker}"
    fi
    capture_lxc "refresh-${marker}" "${CLIENT_INSTANCE}" snap refresh "${SNAP_NAME}"
    capture_client_snap_state "${marker}" refresh
}

capture_client_snap_state() {
    local marker="$1"
    local phase="$2"
    capture_lxc "snap-list-${phase}-${marker}" "${CLIENT_INSTANCE}" snap list --all "${SNAP_NAME}"
    capture_lxc "snap-info-${phase}-${marker}" "${CLIENT_INSTANCE}" snap info "${SNAP_NAME}"
    capture_lxc "canary-${phase}-${marker}" "${CLIENT_INSTANCE}" "${SNAP_NAME}"
    grep -q "marker=${marker}" "${ARTIFACT_DIR}/canary-${phase}-${marker}.log" || die "canary did not print marker ${marker}"
    capture_lxc "snap-changes-${phase}-${marker}" "${CLIENT_INSTANCE}" snap changes
    local change_id
    change_id="$(awk '/(Install|Refresh).*fakestore-canary|fakestore-canary/ {id=$1} END {print id}' "${ARTIFACT_DIR}/snap-changes-${phase}-${marker}.log")"
    if [[ -n "${change_id}" ]]; then
        capture_lxc "snap-tasks-${phase}-${marker}" "${CLIENT_INSTANCE}" snap tasks "${change_id}"
    fi
}

evidence() {
    load_state
    capture_host lxc-list-final lxc list "${STORE_INSTANCE}" "${CLIENT_INSTANCE}"
    capture_lxc fakestore-journal "${STORE_INSTANCE}" journalctl -u fakestore --no-pager -n 500
    capture_lxc client-snapd-journal "${CLIENT_INSTANCE}" journalctl -u snapd --no-pager -n 500
    write_report
}

write_report() {
    load_state
    local report="${ARTIFACT_DIR}/report.md"
    {
        printf '# Fakestore Experiment Report\n\n'
        printf -- '- Store instance: `%s`\n' "${STORE_INSTANCE}"
        printf -- '- Client instance: `%s`\n' "${CLIENT_INSTANCE}"
        printf -- '- Store URL: `%s`\n' "${STORE_URL:-unknown}"
        printf -- '- Snapd fakestore commit: `%s`\n' "${SNAPD_COMMIT:-unknown}"
        printf -- '- Test-key snapd required: `%s`\n' "${TEST_KEY_SNAPD_REQUIRED:-unknown}"
        printf -- '- Client snapd commit if rebuilt: `%s`\n\n' "${CLIENT_SNAPD_COMMIT:-not rebuilt}"
        printf '## Evidence Files\n\n'
        find "${ARTIFACT_DIR}" -maxdepth 1 -type f -printf '- `%f`\n' | sort
        printf '\n## Notes\n\n'
        printf 'This report is generated by the harness. Treat success as proven only when the install, refresh-list, refresh, canary, snap-list, snap-changes, and snap-tasks logs for A, B, and C are present and contain successful command output.\n'
    } > "${report}"
    log "wrote ${report}"
}

destroy() {
    load_state
    for instance in "${CLIENT_INSTANCE}" "${STORE_INSTANCE}"; do
        if instance_exists "${instance}"; then
            run_host lxc delete -f "${instance}"
        fi
    done
}

all() {
    setup
    build_fakestore
    build_canary
    inject_revision 1 A
    install_a
    inject_revision 2 B
    refresh_revision B
    inject_revision 3 C
    refresh_revision C
    seed_real_snaps
    evidence
}

cmd="${1:-}"
case "${cmd}" in
    setup) setup ;;
    build-fakestore) build_fakestore ;;
    configure-client) prepare_client ;;
    build-canary) build_canary ;;
    seed-real-snaps) seed_real_snaps ;;
    publish-snap) publish_snap ;;
    inject-a) inject_revision 1 A ;;
    install-a) install_a ;;
    inject-b) inject_revision 2 B ;;
    refresh-b) refresh_revision B ;;
    inject-c) inject_revision 3 C ;;
    refresh-c) refresh_revision C ;;
    evidence) evidence ;;
    destroy) destroy ;;
    all) all ;;
    -h|--help|help|"") usage ;;
    *) usage >&2; die "unknown command ${cmd}" ;;
esac
