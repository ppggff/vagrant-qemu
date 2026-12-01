# 0.1.0 (2021-12-15)

* Initial release.

# 0.1.1 (2021-12-30)

* Works with basic functions.

# 0.1.2 (2022-01-06)

* Support vm without box.

# 0.1.3 (2022-01-25)
# 0.1.4 (2022-01-25)
# 0.1.5 (2022-01-25)
# 0.1.6 (2022-01-25)

* Add config 'net_device'.

# 0.1.7 (2022-03-26)

* Add basic support to forwarded ports.
* Move unix_socket to `<user_home>/.vagrant.d/tmp`.

# 0.1.8 (2022-05-05)

* Fix port collision problem with default ssh port 2222.
* Export serial port to unix socket for debug.

# 0.1.9 (2022-08-01)

* Set default config for newer qemu (>=7.0.0)

# 0.2.0 (2022-08-31)

* Add config extra_qemu_args'.
* Refine error message, such as 'Invalid qemu dir'.
* Add a 'Force Multicore' to Readme.

# 0.3.0 (2022-09-16)

* Add config extra_netdev_args.
* Replace `nc` with ruby's socket
* Add config control_port, debug_port, no_daemonize config for window host

# 0.3.1 (2022-09-16)

* Fix missing :arch for driver.import(options)

# 0.3.2 (2022-09-20)

* Use kill 0 to check whether a process is running

# 0.3.3 (2022-10-11)

* Fix a compatibility issue about ruby 3.x

# 0.3.4 (2023-03-09)

* Add config 'drive_interface'.

# 0.3.5 (2023-07-27)

* Fix forwarded ports bug. #39
* Add config 'firmware_format', 'ssh_host', 'other_default'.
* Allow no cpu for riscv64.
* Allow more config options to be nil.
* Let id start with "vq_".

# 0.3.6 (2024-02-27)

* Config 'image_path' support array type
* Try to support libvirt box v2 format

# 0.3.7 (2025-02-02)

* Ignore exception after sending 'system_powerdown' cmd, fix windows halt error
* Move pid file to tmp dir
* Be able to auto correct ssh port collisions, new config: ssh_auto_correct

# 0.3.8 (2025-02-21)

* Fix regression that ssh_port is not working #68

# 0.3.9 (2025-02-22)

* Support ssh_port in string (need better error message)

# 0.3.10 (2025-05-06)

* Add support for `qemu_bin` to customize QEMU binary

# 0.3.11 (2025-05-06)

* Re-publish with repacked gem

# 0.3.12 (2025-05-19)

* Add support for extra `-drive` arguments
* Add `extra_image_opts` to customize image creation
* Add support for cloud-init and disks
* Add support for resizing disk on vm setup

# 0.4.1 (2026-06-22)

* `vagrant halt` now reaps QEMU even when the guest was already halted from
  inside (e.g. `sudo systemctl halt`), where the ACPI `system_powerdown` is a
  no-op. Halt escalates: `system_powerdown` -> wait `graceful_timeout` -> QEMU
  `quit` monitor command (clean: flushes and closes the disk images) -> wait
  `graceful_timeout` -> SIGKILL as a last resort (#79)

# 0.4.0 (2026-06-12)

* Advanced networking (opt-in, `advanced_network = true`): dual-NIC `private_network`
  support via vmnet (macOS), TAP (Linux), or the QEMU `socket` netdev, with
  deterministic MAC addresses; static IP delivered through a plugin-built cloud-init
  NoCloud seed ISO (MAC-matched, requires cloud-init in the guest). When
  `config.vm.cloud_init` is also set, its user-data and the generated
  network-config are merged into a single seed
* `net_mode = :socket` is now a thin wrapper around QEMU's `socket` netdev: the new
  `socket_opts` option is emitted verbatim, so you pick the mode yourself —
  `"mcast=230.0.0.1:1234"` (multicast, N-way) or `"listen=:1234"` / `"connect=host:1234"`
  (point-to-point, no root, works on macOS where multicast does not — QEMU binds the
  socket to the multicast group address, which Darwin rejects for sending). For
  listen/connect you decide which VM listens and which connects (it is a 1:1 link,
  not a hub). `mcast_addr` remains as a shortcut for the multicast address
* Fix SSH port not updated after forwarded-port collision auto-correction
* Persist only needed runtime state in options.yml; harden YAML loading
  (`safe_load`); `vagrant halt` reads back the persisted control_port
* Graceful shutdown on halt with configurable `graceful_timeout` (default 60s),
  force kill as fallback
* Host-aware defaults for `arch`/`machine`/`cpu`/`net_device`/`qemu_dir`: detect
  the host arch (Apple Silicon vs Intel) and OS, default to native acceleration
  (`hvf`/`kvm`/`whpx`) with `cpu=host` when guest arch matches the host, and to
  `accel=tcg`/`cpu=max` when emulating; resolve `qemu_dir` from
  `QEMU_DIR`/`HOMEBREW_PREFIX`/per-host path; skip the `qemu_dir` check for
  x86_64 (SeaBIOS) so Intel Macs no longer fail with "Invalid qemu dir" (#59, #50)
* Validate the QEMU binary exists before starting the VM
* Destroy failures now surface the underlying error and preserve the machine ID
* Warn when private_network is configured without `advanced_network`, when the
  network backend needs sudo, and when other unsupported network types are used
* Add test suite: unit + acceptance + e2e (`rake spec:unit|acceptance|e2e`)

# 0.5.0 (2026-07-11)

* `vagrant package` is now supported: export a running QEMU VM into a
  distributable libvirt-format box. The box disk is flattened from its qcow2
  overlay into a standalone qcow2 with `qemu-img convert` (the live VM disk is
  never modified). A single-disk VM produces `box.img`; a multi-disk VM
  produces `box_1.img`..`box_N.img` plus a `disks[]` entry in `metadata.json`.
  `metadata.json` is written with `provider: libvirt` / `format: qcow2` /
  `virtual_size`, and a minimal default Vagrantfile declaring the box `arch` is
  bundled. `--output`/`--include`/`--info`/`--vagrantfile` are handled by the
  core packaging middleware. Environment-specific state — networking, MAC,
  additional disks, DVDs/cloud-init seed ISOs, and firmware — is intentionally
  not baked into the box.

# 0.6.0 (2026-07-21)

* `net_mode = :socket_vmnet` adds no-sudo private networking on macOS: the
  [socket_vmnet](https://github.com/lima-vm/socket_vmnet) daemon holds the root
  vmnet membership and QEMU connects to it as a normal user, so `vagrant up`
  and the other lifecycle commands need no sudo. It reuses the advanced-network
  dual-NIC + cloud-init path — NIC 0 user-mode (SSH + port forwarding), NIC 1
  on socket_vmnet with the configured static IP — giving host↔VM and VM↔VM
  connectivity. On QEMU >= 7.2 QEMU connects to the daemon directly
  (`-netdev stream`); on older QEMU it falls back to the `socket_vmnet_client`
  wrapper (`-netdev socket,fd=3`), chosen automatically by probing the QEMU
  binary. New config: `socket_vmnet_socket` and `socket_vmnet_client` (default
  to the Homebrew prefix). The static IP must fall within the daemon's subnet
  (`--vmnet-gateway`, default `192.168.105.1/24`); see the README. (#41)

# 0.6.1 (2026-07-22)

* Fix `vagrant reload` (and any other same-process halt-then-start, e.g. the
  `vagrant-reload` plugin) failing with a QEMU image write-lock error when a
  custom disk (`config.vm.disk`) was configured. `configure_disks` re-runs on
  every `action_start`, but the driver's attached-disk list only ever
  accumulated, so a reload attached each custom disk twice on the same qemu
  command line. (#41)
* Fix `qemu-img create` unconditionally recreating an already-existing custom
  disk on every `configure_disks` call, which silently wiped the disk's
  contents on every reload (independent of the bug above — resizing an
  existing disk to a new configured size still isn't supported).
* Fix the cloud-init network seed ISO (used by `advanced_network` without a
  core `cloud_init` user-data config, i.e. the `net_mode` examples above)
  being re-registered as a duplicate disk on every same-process reload,
  hitting the same QEMU write-lock error via a different disk.

# 0.6.2 (2026-07-22)

* Fix the default QEMU args crashing the VM on distros whose qemu-kvm build
  doesn't include the legacy parallel port device (e.g. Rocky Linux, and
  likely RHEL and other derivatives). `-parallel null` still instantiates
  that device, just with its output discarded; `-parallel none` — now the
  default — skips creating it entirely, matching how the other default args
  (`-monitor`/`-display`/`-vga`) already disable their optional devices. (#80)

# 0.6.3 (2026-08-12)

* Fix `vagrant up` aborting with `no implicit conversion of nil into Array`
  on macOS whenever `advanced_network` was enabled without also setting
  `net_mode`. The default `net_mode` of `:auto` selects the vmnet backend but
  was never resolved to a concrete mode, so the backend produced no `-netdev`
  arguments for the private network NIC and the command line assembly blew up
  before QEMU was launched. Setting `net_mode` explicitly (e.g.
  `:vmnet_shared`) was the workaround. (#40)

# 0.6.3.vmlab.1

* Separate vmlab diagnostic prerelease maintained by mrmichaeladavis.
* Windows detached launch, local AF_UNIX monitor/serial and process-exit checks.
* Explicit firmware/efi_vars templates with Provider-owned persistent pflash.
* Loopback-default SSH/forwarded ports and refusal to orphan running Machines.

# 0.6.3.vmlab.2

* Optional serial_log_file adds append logging to owned COM1, not a new slot.
* After a confirmed start, runtime.json records actual argv/PID/local endpoints
  and owned firmware/vars paths for read-only observers. Halt retains; destroy
  removes. This record never replaces Vagrant lifecycle authority.
* Changed-file regressions and real QEMU11.1 Windows WHPX/Linux KVM diagnostics
  cover runtime discovery and retained log bytes; no installed SAC/Setup claim.

# 0.6.3.vmlab.3

* Clean cutover box_format and exported metadata provider identity to qemu.
  Canonical qemu boxes are consumed directly; no libvirt alias or relabeling.
* Registration and single/multi-disk export metadata regression coverage.

# 0.6.3.vmlab.4

* Short secure per-Machine POSIX monitor/COM1 sockets independent of Lab roots;
  actual runtime endpoints shared by launch/halt/observer and confirmed-exit
  cleanup. Windows already used independent short OS-temp paths, preserved.
* Standard forwarded_ports capability exposes actual generated host=>guest
  mappings for Vagrant port, including corrected SSH, without config guesses.
* Long-root Linux native lifecycle and Windows endpoint cleanup diagnostics;
  read-only standard port command on the existing live Windows Controller.

# 0.6.3.vmlab.5

* Register Windows remove_public_key guest capability to revoke each supplied
  nonempty RSA/Ed25519 bootstrap line; reuse the unchanged Vagrant WinSSH
  authorized_keys download/upload and ACL-preserving replacement helper.
* Native Windows file/ACL and focused Ruby regressions cover multiline removal,
  unrelated-key retention and unsupported communicator handling. Installed-guest
  unique-key, old-bootstrap rejection and ACL qualification remain separate.
* Preserve .4 lifecycle/ports/pflash ownership; native diagnostic launch uses
  two CPUs/native APIC and explicit governed DLL runtime environment on Windows.

# 0.6.3.vmlab.6

* Optional Provider-owned Linux x86_64 TPM2 using swtpm, private per-Machine NV,
  Unix control and QEMU-provided anonymous local data FD; no TCP/data listener.
* Exact process identity and pidfd termination retain uncertain state, preserve
  NV across halt/reload and remove owned state on destroy. Default TPM-off does
  not require swtpm or pidfd; enabled Windows/other architectures are rejected.
* Real KVM tests prove TPM NV persistence, identity-mismatch refusal, forced halt,
  destroy/no orphan, ordinary CLI exit and actual failed-QEMU launch cleanup.
  No Windows TPM or compliant Windows 11 qualification is claimed.
* Reconcile an already-dead backend when its private socket directory is absent,
  retaining NV on halt and removing the stale owner record without weakening
  existing-directory ownership/symlink checks; native causal-red/green regression.

# 0.6.3.vmlab.7

* Escape commas in every structured QEMU filesystem path, including owned pflash,
  imported and attached disks, local monitor/serial channels and retained logs.
  Native comma-root WHPX/KVM lifecycle regression preserves vars/logs and proves
  restart, local halt, forced halt and confirmed no orphan.
* Classify missing libc pidfd exports as unsupported TPM configuration before
  launching a backend; preserve TPM-off and Windows unsupported boundaries.
* Inspect and persist exact TPM process identity after the existing bounded
  control readiness handshake, retaining immediate pidfd binding and fail-closed
  mismatch cleanup. Native TPM NV/CLI-exit/failed-QEMU/recovery scenarios passed.

# 0.6.3.vmlab.8

* Start Windows QEMU with DETACHED_PROCESS instead of `Process.spawn`. The
  spawned child had stayed attached to the console that ran `vagrant up`, so
  closing an agent tool, terminal or CI step console ended the Machine without
  a guest shutdown. Only the three standard handles are inherited.

# 0.6.3.vmlab.9

* Bind kernel32.dll on first use. 0.6.3.vmlab.8 loaded it when the driver
  loaded, so Vagrant could not load the Provider on Linux or macOS. Do not use
  0.6.3.vmlab.8.
