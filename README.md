# sunbeam-fakestore

This repository contains a disposable LXD-only experiment for testing whether
snapd's upstream `tests/lib/fakestore` can support a fast local snap refresh
loop for VM-based charm workflow testing.

The harness creates:

- `snap-fakestore`: an Ubuntu 24.04 LXD container running snapd fakestore.
- `snap-fakestore-client`: an Ubuntu 24.04 LXD VM whose snapd is pointed at the
  fakestore with `SNAPPY_FORCE_API_URL`.

The canary snap is installed and refreshed through normal snapd store-mediated
commands. The harness never installs the canary with a local snap path or
`--dangerous`.

## Quick Start

Run the full experiment:

```bash
make all
```

Run individual phases:

```bash
make setup
make build-fakestore
make configure-client
make seed-real-snaps
make publish-snap
make build-canary
make inject-a
make install-a
make inject-b
make refresh-b
make inject-c
make refresh-c
make evidence
```

Destroy the disposable LXD instances:

```bash
make destroy
```

## Evidence

Each run writes logs under `artifacts/<timestamp>/`. The symlink
`artifacts/current` points at the most recent run.

Important evidence files include:

- `lxc-list*.log`
- `fakestore-help.log`
- `fakestore-state-rev-*.log`
- `real-snaps-seeded.log`
- `real-snaps-fakestore-state.log`
- `client-snap-version-*.log`
- `install-a.log`
- `refresh-list-B.log` and `refresh-list-C.log`
- `refresh-B.log` and `refresh-C.log`
- `canary-*.log`
- `snap-list-*.log`
- `snap-changes-*.log`
- `snap-tasks-*.log`
- `fakestore-journal.log`
- `client-snapd-journal.log`
- `report.md`

## Notes

The harness first tries distro snapd with the fakestore test root account key.
Upstream snapd tests skip fakestore scenarios unless test keys are trusted, so
the harness falls back to replacing the VM's snapd daemon with a locally built
`withtestkeys` daemon if `snap ack` rejects the test key.

The VM may bootstrap `core24` from the real Snap Store before switching to the
fakestore. The canary snap itself is only served by fakestore.

`make all` runs the canary install and refresh proof before seeding the larger
real snaps. Once the real snaps are present, fakestore refresh responses are
slow enough that the snapd client can hit its store request timeout.

## Seeding Real Snaps

`config/real-snaps.tsv` contains the snap name, revision, tracking channel, and
notes from the current development environment. Run this after `make
build-fakestore`:

```bash
make seed-real-snaps
```

The seeding target runs `snap download --revision` inside `snap-fakestore`,
copies each downloaded `.snap` into `/srv/fakestore`, extracts the real
`snap-id` from the downloaded assertion bundle, generates local fakestore
assertions for that payload, and writes the requested tracking channel to
`/srv/fakestore/channels/<sha3-384>`.

The harness owns only the exact LXD instance names `snap-fakestore` and
`snap-fakestore-client`.

## Iterating On One Snap

Use `configure-client` once to point an existing LXD VM at the fakestore:

```bash
STORE_INSTANCE=snap-fakestore CLIENT_INSTANCE=test-ci make setup build-fakestore configure-client
```

Then publish each locally built snap revision into the store and refresh it from
the VM:

```bash
SNAP_NAME=openstack-hypervisor \
SNAP_ID=wtnUl2mGUjjFg6QI4N7lLQYVmRZSiPDh \
SNAP_REVISION=100001 \
CHANNEL=2026.1/edge \
SNAP_PATH=/path/to/openstack-hypervisor.snap \
make publish-snap

lxc exec test-ci -- snap refresh --list
lxc exec test-ci -- snap refresh openstack-hypervisor
```

Use a monotonically increasing `SNAP_REVISION` for each iteration. The publish
step removes older fakestore payloads for the same snap name so refresh lookups
stay fast.
