# Install-script audit

This describes what actually gets installed/run and why, superseding an earlier version of this document that hand-picked individual `install/*.sh` scripts by name. That approach was wrong — see PLAN.md's "Research finding that changes everything" for the full story. The short version: `omarchy` is a real pacman package, `/usr/share/omarchy/install/` (its complete `install/` tree) ships inside it, and this project runs the real orchestration files (`install/config/all.sh`, `install/post-install/all.sh`) from there wholesale, unmodified, rather than maintaining its own list of which individual scripts to call.

## What actually runs

`build/_inside-container.sh` sources exactly two files, straight from the installed `omarchy` package, via their own real `helpers/logging.sh`:

- `install/config/all.sh` — theme-system, docker (a documented no-op — see below), snapper, locate, `enable-services.sh` (see the override note below), `firewall.sh`, and whatever else this file lists in whatever `omarchy` version is pinned. New entries upstream adds here are picked up automatically the next time the build runs against a newer pin — nothing in this repo needs to change.
  - Invoked *without* `set -e` in the shell that sources it. A real build run showed why: `install/config/all.sh`'s body is a flat sequence of bare `run_logged "..."` calls with no `|| true`, and `run_logged` is explicitly designed to capture-and-continue on a failing script (it logs `Failed: script (exit code: N)` and returns rather than propagating a hard stop). Adding `set -e` around the whole chain ourselves turned one script's expected failure (`snapper.sh`, next item) into the rest of the chain — `locate.sh`, `enable-services.sh`, `firewall.sh` — silently never running at all. Fixed in `build/_inside-container.sh`.
  - `snapper.sh` fails in this environment: `Failure (org.freedesktop.DBus.Error.FileNotFound)` — snapper's D-Bus-backed config creation has nothing to talk to / no btrfs target to configure here. Left to fail and be logged, exactly like any other hardware/environment mismatch this project doesn't special-case — matches the open item already flagged for this script before it was confirmed.
  - The `limine` package's own pacman hook (`Deploying Limine after upgrade...`) fails on every `pacman` transaction with `ERROR: FAT32 boot partition not found` — expected and harmless (there is no ESP under WSL2), logged by pacman as a failed hook but does not abort the transaction or the build.
- `install/post-install/all.sh` — pacman.conf/mirrorlist restore, udev, localdb. Its `pacman.sh` references `$OMARCHY_PATH/default/pacman/pacman-stable.conf` and `mirrorlist-stable`; those aren't shipped in any runtime package (confirmed by inspecting the real package's contents — it ships only `etc/skel/*` and `usr/share/omarchy/*`, no `default/`), so `build/_inside-container.sh` recreates them at the expected path from the same bootstrap files it already fetched to get pacman working in the first place. That's the one adaptation this category needs — the script itself is untouched.

## What deliberately never runs

**`install/hardware/*`, as a category.** No matching hardware exists under WSL2 for any of it to detect — per-laptop-vendor fixes, GPU-vendor driver installs, kernel swaps ("Swap in the Panther Lake kernel before anything pulls DKMS modules in", per `install/hardware/all.sh`'s own comment). Neither `install/config/all.sh` nor `install/post-install/all.sh` calls into this directory itself, so it's simply never reached — not something this project has to separately skip. The one exception is `install/post-install/pacman.sh`'s own conditional (`lspci`-gated) sourcing of `install/hardware/pacman.sh` (adds a MacBook-T2-specific pacman repo) — that's the real script's own behavior, left alone rather than special-cased around.

**Kernel/DKMS packages**, via `pacman.conf`'s `IgnorePkg` (set in `build/_inside-container.sh`): `linux linux-firmware linux-headers linux-ptl* linux-t2* linux-firmware-marvell *-dkms`. Verified empirically to not appear anywhere in the real `omarchy` package's dependency closure — this is a pure safety net, not something expected to ever actually trigger, and it's a glob-pattern rule rather than a name list, so it doesn't need updating if upstream adds a new hardware-specific DKMS package later.

`mkinitcpio` is deliberately **not** in this list, despite looking just as kernel-adjacent as everything else here. A real build attempt with it included failed outright: `limine-mkinitcpio-hook` (a real, unavoidable dependency of the real `omarchy` package) hard-depends on `mkinitcpio`, so ignoring it made `omarchy` itself uninstallable (`unable to satisfy dependency 'mkinitcpio' required by limine-mkinitcpio-hook`). Letting `mkinitcpio` install is harmless: its hooks only ever fire on a `linux`/kernel package transaction, and `linux` itself stays excluded, so those hooks never actually trigger.

## What's installed but not enabled

Everything else `omarchy` and `omarchy-base.packages` bring along installs for real: `hyprland`, `greetd` (`sddm` before omarchy 4.6), `quickshell`, `uwsm`, `limine`, `limine-mkinitcpio-hook`, `limine-snapper-sync`, `snapper`, `btrfs-progs`, `xorg-server`, `mesa`, the full GUI/Wayland stack, `efibootmgr`/`efivar`, everything. None of it is excluded from the package set — it's real Omarchy, installed as real Omarchy installs it. The only intervention is a short, explicit override in `build/_inside-container.sh`, applied *after* the real `install/config/enable-services.sh` (part of `install/config/all.sh`) has already run and enabled everything upstream normally enables:

```
systemctl disable greetd.service            # no display in v1; would fail/retry every boot otherwise
systemctl disable cups.service cups-browsed.service avahi-daemon.service  # security: no always-on network-facing daemons by default
systemctl disable getty@tty1.service          # systemd's own default: no usable VT under WSL2, agetty exits at once and leaves every boot "degraded"
```

`power-profiles-daemon` and everything else upstream enables is left alone — no functional conflict, no security concern, no reason to override it.

Separately, `NetworkManager.service`, `systemd-resolved.service`, `systemd-networkd.service`, and the `systemd-tmpfiles-*`/`tmp.mount` units are **masked** (not just disabled) per Microsoft's own WSL custom-distro guidance (https://learn.microsoft.com/en-us/windows/wsl/build-custom-distro, "Systemd recommendations") — these are listed there as known to cause issues under WSL for *any* distro, a WSL-platform concern rather than something specific to Omarchy.

## First-boot provisioning: the real binary, not a rewrite

`/usr/bin/omarchy-provision-owner` — the real ~1100-line binary, shipped in the `omarchy` package — is used completely unmodified. Read in full (not just skimmed) to confirm this is actually safe:

- LUKS re-keying is gated on `[[ -f $PROVISIONING_DIR/luks-key ]] || return 0` — a pure no-op with no staged LUKS key, which there never will be for us. This is the script's own designed behavior for an unencrypted install, not something that needs patching.
- "Hands off to the display manager" (SDDM before 4.6, greetd since) turns out to be nothing more than `Before=display-manager.service` unit *ordering* in the real `.service` file (not used here — see below) — the script itself never execs or blocks on a display manager. Since `greetd.service` is disabled (see above), nothing hands off to anything; the script just finishes.
- It already self-checks `[[ -f $PROVISIONING_DIR/pending ]] || exit 0` on entry (its own line 25) — safe to invoke directly without a systemd `ConditionPathExists` gate duplicating that check.
- Its `finalize_user()` step already runs the equivalent of `omarchy-provision-user`, which itself does `source "$OMARCHY_INSTALL/user/all.sh"` — i.e. calling this one binary already correctly runs all the real per-user setup (theme seeding, xdg-user-dirs, dev-tool installs, etc.), with correct `$HOME`/`$OMARCHY_USER_NAME` context, automatically. No separate per-user script wiring needed.

### How it's actually triggered (current, final mechanism)

`/etc/wsl-distribution.conf`'s `[oobe] command = /usr/local/bin/omarchy-wsl-oobe` — WSL's own officially documented first-run mechanism (supported since WSL 2.4.4, https://learn.microsoft.com/en-us/windows/wsl/build-custom-distro), the same one Ubuntu/Debian's WSL distros use for their "create a UNIX user" prompt. WSL's own launcher runs this command the first time a shell is opened for the distribution — **before any shell or rc-file even exists** for that session, let alone a race against one. `wsl/oobe.sh` (installed as `/usr/local/bin/omarchy-wsl-oobe`) just calls the real binary through the same `flock -n` guard as before, then `wsl/apply-default-user.sh`, and deliberately never returns non-zero (WSL's own contract: a non-zero `oobe.command` locks the user out of a shell entirely — a cancelled/failed attempt should leave a root shell to retry from, not lock anyone out).

This replaced three rounds of shell-rc-file-based triggers (incidents #1–#3 below), each a real, repeatable fix that still weren't reliable end to end. Kept for the record — the actual lesson learned is in the paragraph after incident #3, not in any of the individual fixes.

### First boot under kmscon (Omarchy 4.6)

From 4.6, `omarchy-provision-owner`'s `main()` draws the whole setup form inside kmscon: `install/provisioning/kmscon.sh`'s `omarchy_kmscon` execs `kmscon ... --login -- <setup command>`, with `OMARCHY_KMSCON=1`, `OMARCHY_KMSCON_XKB` and `OMARCHY_KMSCON_FACE` exported for the command it runs. 4.5.0 had no kmscon at all. kmscon needs a real VT and a KMS display; WSL2 has neither. Run unchanged under `oobe.command` (WSL 3.0.5, 2026-12-20) it logs:

```
vt: using tty /dev/pts/2
Warning: vt: cannot find the currently active VT (25): Inappropriate ioctl for device
Error: drm_shared: Device /dev/dri/card0 doesn't support universal planes, using legacy
Error: video_drm2d: driver does not support dumb buffers
Error: seat: cannot create video device /dev/dri/card0 on seat seat0: -95
```

WSL does expose `/dev/dri/card0`, but it can't give kmscon a dumb buffer, and there is no `/dev/fb0` to fall back to. kmscon doesn't exit on this either: it sits there with no video device, so first launch showed a blank window that never prompted, and setup's own retry and root-shell fallback never ran.

**How it's handled:** under WSL the terminal the form needs already exists, the one WSL's launcher opened for `oobe.command`. `wsl/kmscon-stand-in.sh` (installed as `/usr/local/lib/omarchy-wsl/kmscon-stand-in/kmscon`) takes kmscon's place for that one run: it skips kmscon's options and runs the command after `--` in the controlling terminal. `wsl/oobe.sh` puts that directory first on `PATH` only for the `omarchy-provision-owner` it starts; the real `kmscon` package stays installed and untouched everywhere else. kmscon's options are all about drawing on a console (VT, fonts, palette, XKB layout), which Windows' terminal does instead.

Why a stand-in rather than setting `OMARCHY_KMSCON=1` directly: `omarchy-provision-owner` is still the real, unmodified binary, and it keeps everything it does around kmscon. When the chosen language or keyboard differs from what kmscon was started with, setup saves its answers to its resume file and exits 75; upstream's own loop then starts kmscon (here, the stand-in) again and setup carries on from the account step. With only `OMARCHY_KMSCON=1` set there is no outer loop, so picking any language or keyboard but the defaults would end setup half-way. The retry prompt and root-shell fallback work as upstream wrote them.

Verified end to end on real hardware (WSL 3.0.5, 2026-12-20): a fresh `wsl --install --from-file` image, first launched through `wsl.exe -d` so WSL's own `oobe.command` fired. The splash and form drew in the terminal; choosing Deutsch and a German keyboard took the relaunch path (the stand-in ran twice, per `/run/omarchy-provision-owner/kmscon.log`); "Nein, ändern" on the summary went back through language and keyboard as upstream intends; setup ran to 100% and dropped into the new user's shell. A restart then opened straight as that user with no setup, `pending` gone, timezone as chosen, and `systemctl is-system-running` = `running`.

### Incident: why this isn't triggered by `omarchy-provision-owner.service`

The first pass at this (before the pivot documented in PLAN.md) used the real `omarchy-provision-owner.service` unit — `ConditionPathExists=.../pending`, `TTYPath=/dev/tty1`, `TTYReset=yes`, `TTYVHangup=yes`. On a real `wsl --import` + boot, nothing appeared — the session landed straight into a root shell. `systemctl status`/`journalctl -u` showed the unit really did start, then:

```
Main PID: 176 (code=killed, signal=HUP)
```

`TTYVHangup=yes` forces a `vhangup(2)` on the tty to reclaim it from a previous session (a getty, or SDDM waiting to start) — on bare metal there's a previous session to evict, under WSL there isn't, so it hung up its own just-started process. Even fixed, there's no confirmed guarantee WSL's actual interactive session is what's attached to `/dev/tty1` in the first place.

The fix (`wsl/arm-first-boot.sh`) doesn't touch the binary or its `.service` unit at all — it just doesn't use the `.service` unit as the trigger. Instead, a hook in `/root/.bashrc` (+ `.bash_profile` sourcing it, so both login and non-login interactive shells pick it up) calls `/usr/bin/omarchy-provision-owner` directly, guarded with `flock -n` (so two simultaneous `wsl -d` windows run it exactly once). Whatever terminal WSL actually attaches you to, that's the shell whose startup runs it — no attachment-mechanism assumption required. This is a genuine WSL-vs-bare-metal environment difference in *how* the real binary gets invoked, not a modification of the binary or a decision to reimplement it. (The exact trigger point within shell startup took two more rounds to get right — see incidents #2 and #3 below.)

### Incident #2: `$- == *i*` doesn't reliably hold under WSL's own launch

The first version of the `.bashrc` hook guarded on `[[ $- == *i* ]]` alone. On a real Windows/WSL2 machine, this regressed: `wsl -d omarchy` dropped straight into a root shell with no prompt at all, same symptom as incident #1. Debugging directly on the live instance (a temporary logging stand-in for the hook, restored afterward) showed the actual live session's `$-` came back as `hB` — no `i` — despite it being an entirely ordinary, human-attended login: `/proc/<pid>/cmdline` showed a clean `-bash` invocation (no `-c`, no extra args) with fds 0/1/2 all pointing at a real `/dev/pts/N`. By every normal rule bash documents for determining interactivity, that shell should have set the `i` flag. It didn't. Whatever WSL's launcher does differently from a plain terminal login isn't fully understood, but it's real and repeatable.

Fixed (at the time) by checking the more fundamental thing this guard actually cares about — is a terminal really attached — instead of trusting bash's own self-determination: `{ [[ $- == *i* ]] || { [[ -t 0 ]] && [[ -t 1 ]]; }; }`. `-t 0`/`-t 1` ask the kernel directly whether stdin/stdout are terminal devices, verified in isolation to correctly distinguish a real pty-backed session (matches) from a piped/scripted one (doesn't) regardless of what bash's `$-` reports. This turned out not to be the real (or at least not the only) problem — see incident #3 — but it's kept anyway since it's a strictly more robust check with no downside.

### Incident #3: the real invocation *point* was the problem, not the guard condition

Even with incident #2's fix, the same symptom kept recurring on real hardware: `wsl -d omarchy` still dropped straight to a root shell with zero visible output — no splash, no error, nothing. Extensive live debugging (temporary logging stand-ins, checking `/proc/<pid>/environ`, `stty size`, process trees, even a raw test write straight to the session's pty device) chased two red herrings before finding the real cause:

- **Terminal size was genuinely `0 0`** on a fresh session (`stty size` on the real pty reported it), which was real and worth fixing (force a sane size, and `TERM` too if it came back `dumb` — another real, confirmed finding, both now applied right before the binary is invoked), but fixing both didn't resolve the actual symptom.
- The real binary, once invoked this way, stayed alive for 100+ seconds, deep in a genuinely-blocked state — consistent with `omarchy-provision-owner`'s own `wait_console_stable`/`greeter_screen` logic sitting at its "Press Return to Start Setup" splash, waiting for input that was never visibly delivered to the user.

The actual finding: running `omarchy-provision-owner` **by hand**, from an already-started interactive shell, worked *perfectly* — full splash, full form, real account created, all the real per-user `install/user/*.sh` setup ran correctly. Running the identical binary from **inside `.bashrc`, inline, during shell startup**, produced no visible output at all, every time. The most likely explanation: bash has not yet fully taken control of the terminal (job control / becoming the terminal's foreground process group) at that exact point during interactive shell initialization — enough to silently break a raw-terminal, animation-driving TUI, even though a plain shell prompt works fine at the same point.

Fixed by moving the trigger to `PROMPT_COMMAND` instead of running inline in `.bashrc`'s body. `PROMPT_COMMAND` runs immediately before the first prompt is displayed — after the shell is fully interactive — matching the working manual-invocation case exactly. It also only exists in interactive shells to begin with, which subsumes incident #2's interactivity guard more reliably than either of the checks tried before it.

**Related, separate WSL quirk found along the way**: `wsl --terminate <distro>` (stopping just that one distro) was not sufficient to make WSL re-read a `wsl.conf` change — the instance kept starting as root even after the new `[user] default=` was written and the distro terminated and restarted. `wsl --shutdown` (stopping the entire WSL VM) reliably picked it up. `wsl/apply-default-user.sh`'s own printed instructions and the README use `--shutdown`, not `--terminate`, for this reason.

**Appeared resolved, then wasn't**: one fully fresh `wsl --import` (no manual `omarchy-provision-owner` invocation) did show the real splash screen automatically and complete the entire flow unattended — this was genuinely called "confirmed resolved" at the time. One red herring surfaced verifying it: an old `omarchy-provision-owner` process left running from *hours* earlier (a leftover from this same debugging session) was still holding the `flock` lock during one attempt, unrelated to the actual fix. But a subsequent, fully clean test — full Windows reboot, fresh unregister/import, no leftover state possible at all — reproduced the exact same "straight to a root shell" symptom again. `PROMPT_COMMAND` was a real improvement over the first two attempts, but still not reliable: process inspection on that failed attempt showed the real splash *had* rendered — on a different pty than the one the session was actually attached to. Same underlying category of problem as incidents #1–#2, not actually fixed by changing where in shell startup the trigger lived.

**The actual lesson, after three rounds of this**: every one of incidents #1–#3 was a shell/rc-file trick trying to guess the right moment to grab a terminal WSL itself was still in the middle of setting up — and no amount of picking a different moment (a systemd unit, an inline `.bashrc` command, `PROMPT_COMMAND`) fixes a race against a process that isn't ours to synchronize with. The fix wasn't a fourth guess at shell-startup timing — it was to stop using a shell-startup hook at all, in favor of WSL's own first-run mechanism (`/etc/wsl-distribution.conf`'s `oobe.command`, described above), which runs *as part of* WSL setting up that session's console, not racing against it from inside a shell that WSL is itself still in the middle of setting up.

### Incident #4: `oobe.command` itself never fired either — it isn't wired up for `wsl --import` at all

The `oobe.command` build (above) was shipped and re-tested on a genuinely fresh real-hardware cycle (`wsl --unregister`, Windows reboot, fresh `wsl --import`, `wsl -d omarchy`) — same "straight to a root shell" symptom, this time with *zero* live debugging possible from inside the guest (there's no hook left to instrument; either WSL invokes `oobe.command` or it doesn't). That prompted going back to primary sources instead of instrumenting another guess, per direction actually given: check how a real, working WSL distro's own docs describe this, instead of empirically prodding ours.

Two of Microsoft's own docs, read directly, settle this:

- [`build-custom-distro.md`](https://learn.microsoft.com/en-us/windows/wsl/build-custom-distro) — the doc that defines `oobe.command` at all — frames its entire lifecycle around the `.wsl`-file flow. Its own "Test the distribution locally" section tests a `wsl-distribution.conf`-bearing tarball via a `DistributionListUrl` registry override plus `wsl --install test-distro-v1` — never `wsl --import`. Its "Create a `.wsl` file extension" section is explicit that the double-click flow is what "install[s] correctly on Windows" and needs `oobe.defaultName` "for this double-click experience to function properly." `wsl --import` is never mentioned anywhere on the page.
- [`use-custom-distro.md`](https://learn.microsoft.com/en/windows/wsl/use-custom-distro) — Microsoft's own doc *specifically* for `wsl --import` — never mentions `wsl-distribution.conf` or `oobe` even once. Its own "Add WSL specific components like a default user" section instead walks through **manually** creating a user, by hand, after importing (`adduser`, `passwd`, hand-appending `/etc/wsl.conf`'s `[user] default=`, then `wsl --terminate` + relaunch) — presented as the normal, expected way to get a non-root user with `--import`, not a workaround. If `oobe.command` fired for `--import` the way it does for `--install`, this section would have no reason to exist.

Between these two, the conclusion is no longer a guess: **`oobe.command` is part of the "modern distribution" registration path (`wsl --install <name>`, `wsl --install --from-file`, or double-clicking a `.wsl` file) — not the plain `wsl --import`/tarball path this project's v1 has been using all along.** `wsl-distribution.conf` sitting in the rootfs is necessary but not sufficient; the installation *method* has to be one that WSL's own launcher treats as a "distribution install" in the first place, and `--import` structurally isn't one of those, regardless of how correct the file's contents are. This is a real gap in this project's own architecture assumption, not a flaky/unreliable mechanism (unlike, separately, real-world reports that even the correct flow isn't bug-free — see `microsoft/WSL#13051`, an open issue where Ubuntu's own official `.wsl`-based, `wsl --install`-driven distro currently fails partway through its own `oobe.command` on WSL 2.5.7.0).

**Resolution, confirmed on real hardware**: `build/_inside-container.sh` now also copies the tarball to `dist/omarchy-v1.wsl` (same bytes, renamed — no extra manifest/metadata needed for local `--from-file` use, per Microsoft's own doc), and `README.md`'s Quickstart now documents `wsl --install --from-file dist\omarchy-v1.wsl` as the supported install path instead of `wsl --import`. Tested end to end: `oobe.command` fired immediately on a fresh `wsl --install --from-file`. `wsl --import` is no longer a documented/supported way to install this image — it still produces a bootable rootfs, but first-boot provisioning will never run under it, for the structural reason above, not a bug in this repo's own code.

### The genuinely new, WSL-only pieces

- `wsl/oobe.sh` (installed as `/usr/local/bin/omarchy-wsl-oobe`) and `wsl/wsl-distribution.conf` — the glue that hooks the real binary up to WSL's own first-run mechanism. Bare metal has no `oobe.command` concept; this is the one place this project defines its own entry point, and it does nothing but call the real binary.
- `wsl/apply-default-user.sh`, called right after `omarchy-provision-owner` exits. Bare metal has no concept of "the WSL default user" for a launcher to pick either — this finds the newly-created account and writes it into `/etc/wsl.conf`'s `[user] default=`, as a defense-in-depth backstop alongside `wsl-distribution.conf`'s own `oobe.defaultUid = 1000` (which should make WSL pick up the new user immediately, in the same session, with no restart needed — `apply-default-user.sh`'s restart-required path is the fallback if that doesn't hold for some reason).

Everything else about first-boot provisioning is the real thing.

## Corrections this pivot resolved for free

Several things patched around in the previous (hand-curated) version of this build turned out to be artifacts of that same over-exclusion, not genuine WSL incompatibilities:

- `install/config/increase-lockout-limit.sh` previously failed outright (`sed: can't read /etc/pam.d/sddm-autologin`) because the `sddm` package had been excluded from the manifest. Once `sddm` installs for real (as a real dependency of the real `omarchy` package), that file exists, and the real script needs no patching or replacement at all.
- The earlier "copy `default/` into `/etc/skel`" step — invented, with no upstream equivalent — was the direct cause of a cluttered home directory (system-level dotfile *source* like `limine/`, `sddm/`, `systemd/`, `pacman/`, `libalpm/` landing in a user's home). The real `omarchy` package ships its own correctly-shaped `etc/skel/*` payload; pacstrap lays it down automatically, and `useradd -m` (inside the real `omarchy-provision-owner`) picks it up the normal way. No copying step of our own is needed at all.

## Open items

- [x] First-boot setup under kmscon from Omarchy 4.6 — handled by the kmscon stand-in and confirmed end to end (see "First boot under kmscon" above).
- [ ] Empirically verify a sample of hardware-gated `bin/omarchy-*` runtime scripts (battery, brightness, bluetooth, hw-nvidia, etc.) degrade cleanly with no hardware present — not yet checked against a real running instance.
- [x] `install/config/snapper.sh` fails as predicted (D-Bus `FileNotFound`) — confirmed harmless, logged, doesn't block the rest of the chain (see above).
- [x] `install/config/firewall.sh` (also run unmodified) does not hang — confirmed completing cleanly in a real build log (`Default incoming policy changed to 'deny'` ... `Completed: .../firewall.sh`).
