You are an engineering agent working on a disposable local experiment.

Goal:
Prove whether snapd's fakestore can support a fast local snap refresh loop suitable for charm workflow testing.

Target architecture:
- One LXD container named snap-fakestore that runs snapd's fakestore.
- One LXD VM named snap-fakestore-client that runs snapd configured to source snaps from that fakestore.
- A locally built test snap is injected into fakestore as revision N.
- The VM installs the snap through normal snapd store-mediated commands, not via `snap install ./file.snap --dangerous`.
- A second locally built test snap is injected as revision N+1.
- The VM detects the update using `snap refresh --list` and successfully refreshes using `snap refresh <snap-name>`.
- Produce a reproducible script or runbook.

Context and constraints:
- This is an experiment, not a production setup.
- Do not use the real Snap Store for upload/release.
- Do not solve this by side-loading the snap into the client VM with `--dangerous`.
- Prefer Ubuntu 24.04 LXD images unless a different Ubuntu release is required by snapd/fakestore.
- Use disposable LXD instances and make the experiment easy to destroy/recreate.
- Use only public snapd/fakestore code and local artefacts.
- The snapd fake store lives in the snapd source tree under `tests/lib/fakestore`.
- Historical notes indicate that `fakestore new-snap-revision` can take a `.snap`, write store state under `--dir`, and optionally accept `--snap-rev-json` to override assertion headers.
- Historical notes also indicate that the snapd client may need to be built with test-key support, for example with `-tags withtestkeys`, and that fakestore may not implement every store endpoint. Treat this as a hypothesis to validate, not as guaranteed fact.

Primary success criteria:
1. `snap-fakestore` is running fakestore and reachable from the VM over the LXD network.
2. `snap-fakestore-client` snapd is configured to use the fakestore endpoint.
3. A test snap can be installed on the VM using normal store-style snap commands, not local side-loading.
4. A new local build of the same snap can be injected into fakestore as a newer revision.
5. `snap refresh --list` on the VM shows the update.
6. `sudo snap refresh <snap-name>` updates the snap to the newer revision.
7. `snap list --all <snap-name>`, `snap changes`, and `snap tasks <change-id>` prove the refresh happened.
8. The final answer includes the exact commands, files changed, logs, and any limitations found.

Secondary success criteria:
- Demonstrate the same refresh loop twice: revision N → N+1 → N+2.
- Record whether the setup works with distro snapd, snapd snap, or only a locally built snapd with test keys.
- Record the minimal required snapd patches/configuration.
- Record whether confinement, base snaps, and assertions behave as expected.
- Make the resulting harness suitable for a later charm/Juju integration test.

Important non-goals:
- Do not build a production Snap Store replacement.
- Do not involve Enterprise Store unless fakestore proves impossible.
- Do not publish revisions to the real Snap Store.
- Do not modify the charm yet.
- Do not claim success from a local `--dangerous` install; that is explicitly not the workflow being tested.

Research phase:
1. Inspect the current snapd source tree.
   - Locate `tests/lib/fakestore`.
   - Locate the fakestore command source.
   - Find usage examples in snapd tests.
   - Search for `new-snap-revision`, `STORE_ADDR`, `SNAPPY_FORCE_API_URL`, `withtestkeys`, and any fakestore-related environment variables or test helpers.
2. Read the current code rather than relying only on old forum posts.
3. Identify how snapd tests configure a client to talk to fakestore.
4. Identify whether the client needs:
   - a locally built snapd;
   - test root certificates or assertion keys;
   - environment variables;
   - systemd drop-ins;
   - `/etc/systemd/system/snapd.service.d/*.conf`;
   - snapd config files;
   - seeded assertions.
5. Summarise the exact mechanism before implementing.

Implementation phase A: infrastructure
1. Create a clean LXD network if needed, or use the default LXD bridge.
2. Launch the fakestore container:

   lxc launch ubuntu:24.04 snap-fakestore

3. Launch the client VM:

   lxc launch ubuntu:24.04 snap-fakestore-client --vm

4. Ensure basic connectivity:
   - container can reach the internet for apt/git/go build dependencies;
   - VM can reach the fakestore container IP and port;
   - host can push files into both instances.

5. Install required packages in the fakestore container:
   - git
   - golang or whatever snapd currently requires
   - make
   - build-essential
   - squashfs-tools
   - snapcraft if useful for building the test snap, unless building happens on the host

Implementation phase B: build or obtain fakestore
1. Clone snapd in the fakestore container:

   git clone https://github.com/canonical/snapd.git /root/snapd

2. Build fakestore from the current tree.
3. Run `fakestore --help` and capture output.
4. Run `fakestore new-snap-revision --help` and capture output.
5. Create a persistent fakestore state dir, for example:

   /srv/fakestore

6. Start fakestore bound to the container network IP, not `0.0.0.0` if that causes download URLs to point at `0.0.0.0`.
   - Determine the container IP.
   - Bind explicitly to `<container-ip>:11028`.
   - Capture logs.

Implementation phase C: create a canary snap
1. Create the smallest possible canary snap, for example `fakestore-canary`.
2. It should expose a command that prints:
   - snap name;
   - expected marker string;
   - build timestamp;
   - revision marker embedded at build time.
3. Build version A with marker `A`.
4. Build version B with marker `B`.
5. Build version C with marker `C`.
6. Keep the snap name constant across builds.
7. Keep the snap ID/assertion identity consistent if fakestore requires explicit snap-rev JSON.
8. Document whether the snap needs to be registered anywhere. It should not require real store registration for this experiment.

Implementation phase D: inject revision A into fakestore
1. Use `fakestore new-snap-revision` against canary build A.
2. Put generated files under `/srv/fakestore`.
3. Inspect generated state:
   - snap file location;
   - assertions under `/srv/fakestore/asserts`;
   - generated snap-revision assertion;
   - snap ID;
   - revision number.
4. If the generated assertion defaults are wrong, create a `snap-rev-json` override and retry.
5. Restart fakestore if required.
6. Capture all commands and output.

Implementation phase E: configure client snapd
1. Start from a clean VM.
2. Inspect distro snapd:
   - `snap version`
   - systemd unit files
   - snapd environment
3. Try the least invasive configuration first, based on current snapd test helpers discovered in the research phase.
4. If distro snapd cannot talk to fakestore due to assertion/test-key issues, build/install snapd with test-key support in the VM.
5. If building snapd is needed:
   - document exact build commands;
   - document how systemd is pointed at the built snapd;
   - document how to revert to distro snapd.
6. Configure the VM to use the fakestore endpoint.
7. Restart snapd.
8. Verify with logs that snapd is contacting fakestore, not the real store.
9. Keep a running log from both sides:
   - `journalctl -u snapd -f` on the VM;
   - fakestore access logs on the container.

Implementation phase F: install from fakestore
1. Attempt:

   sudo snap install fakestore-canary --channel=latest/stable

   or whichever channel fakestore exposes.

2. Do not use `--dangerous` and do not pass a local file path.
3. If install fails:
   - capture the exact snapd error;
   - capture fakestore logs;
   - identify whether the missing piece is an endpoint, assertion, snap declaration, account key, channel map, base snap, auth nonce, or download URL.
4. Fix one cause at a time.
5. Once install works, prove:

   snap list fakestore-canary
   fakestore-canary
   snap info fakestore-canary
   snap changes
   snap tasks <change-id>

6. The command output must show marker `A`.

Implementation phase G: refresh from revision A to B
1. Inject build B using `fakestore new-snap-revision`.
2. Ensure fakestore advertises build B as a newer revision on the same channel.
3. On the VM, run:

   snap refresh --list
   sudo snap refresh fakestore-canary
   snap list --all fakestore-canary
   fakestore-canary
   snap changes
   snap tasks <change-id>

4. The command output must show marker `B`.
5. Confirm that the operation was a store-mediated refresh.
6. Confirm that no local snap path or `--dangerous` path was used.

Implementation phase H: refresh from B to C
1. Repeat the same process with build C.
2. Prove `snap refresh --list` sees C.
3. Prove `snap refresh fakestore-canary` updates the client.
4. Confirm marker `C`.

Troubleshooting strategy:
- If snapd errors with nonce/auth endpoints, inspect whether the client performed some operation before switching store endpoints, and whether current fakestore supports the endpoint.
- If snapd rejects assertions, inspect the generated snap-revision, snap-declaration, account-key, and model/trust setup.
- If snapd downloads from `http://0.0.0.0:11028/...`, bind fakestore to the concrete LXD container IP.
- If base snaps are missing, decide whether to:
  - preinstall bases from the real store before switching to fakestore;
  - seed base snaps into fakestore;
  - use a canary snap with an already-present base.
- If the install path needs the real store once, document that clearly and separate bootstrap from refresh testing.
- If distro snapd cannot be made to trust fakestore, switch to locally built snapd with test keys and document exactly why.
- If fakestore cannot support install but can support refresh of an already-installed asserted snap, document that narrower result and prove the refresh case.

Evidence requirements:
For every success claim, include commands and output snippets. At minimum capture:
- `lxc list`
- fakestore command line and logs
- `snap version`
- snapd service override/configuration
- fakestore state directory tree
- generated assertion headers, redacting only secrets if any
- `snap install` output
- `snap refresh --list`
- `snap refresh` output
- `snap list --all`
- `snap changes`
- `snap tasks`
- output of the canary command after each revision

Deliverables:
1. A concise final report with:
   - whether the experiment worked;
   - which snapd version/commit was used;
   - whether test-key snapd was required;
   - whether installation from fakestore worked;
   - whether refresh from fakestore worked;
   - known limitations;
   - next step for integrating with a Juju charm test.
2. A reproducible `README.md`.
3. A script or Makefile with targets similar to:

   make setup
   make build-fakestore
   make build-canary REV=A
   make inject REV=A
   make configure-client
   make install-canary
   make refresh-canary REV=B
   make refresh-canary REV=C
   make collect-logs
   make clean

4. If full success is impossible, leave behind the closest working partial harness and explain exactly where the blocker is.

Definition of done:
The task is done only when one of these is true:

A. Full success:
   A clean LXD VM installs `fakestore-canary` from fakestore, then refreshes A→B→C from fakestore, using normal snap commands and no local side-loading.

B. Partial success:
   A clean LXD VM cannot install from fakestore, but an already-installed asserted snap can refresh A→B→C from fakestore. The setup and limitation are documented.

C. Negative result:
   The current snapd fakestore cannot support this workflow without substantial snapd changes. The exact missing endpoint/configuration/assertion problem is identified with logs and code references.

Be strict about evidence. Do not mark the experiment as successful just because a snap can be installed with `--dangerous`; that does not satisfy the goal.
