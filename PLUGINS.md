# Built-in plugin suite

This build is based on **Cyanide-terminus Beta 9 (2.0.11)** and adds the
features of five community projects as built-in plugins on top of upstream
Beta 9. Bundle ID: `com.jbjf.cyanide1` (extension `com.jbjf.cyanide1.controls`).
Upstream Beta 9 also includes **Cylinder** (kept from upstream Beta 9, with its
newer Cylinder-Reborn fixes).

**No plugin runs its own exploit.** There is no vendored Terminus, KRW, KASLR
or RemoteCall stack from the upstream projects. Every plugin is wired onto
Cyanide's own beta-9 primitives:

- kernel access: Cyanide's Terminus backend (`terminus_backend_*`,
  `kread64`/`kreadbuf`, `kutils`, `offsets`, `TaskRop/VM`) — the plugin code
  never calls `krw_init`/`krw_deinit`;
- SpringBoard work: Cyanide's existing SpringBoard RemoteCall session (the
  Duo general session on iOS 27) through `tweaks/remote_objc`
  (`r_class` / `r_msg2_main*`) and `TaskRop/RemoteCall.h`
  (`remote_read`/`remote_write`);
- tweak lifecycle: the standard Installer / `settings_run_actions` pipeline
  (enabled key, pending marker, SpringBoard session, live loops, cleanup
  table, respring/termination cleanup).

## Tweak packages (Installer → Plugins, Settings → Tweaks)

| Package | Source project | What it does | Lifecycle |
| --- | --- | --- | --- |
| **Snow Helper** | [jiuyi155/SnowHelper](https://github.com/jiuyi155/SnowHelper) (GPL-3.0) | Stella-style 3D snowfall on the Home Screen, Lock Screen and Dock (`CAEmitterLayer` / `CAEmitterCell`). Colour, density, speed, wind, behind-icons and Dock snow are adjustable and hot-update while live. | One-shot overlay in SpringBoard; respring removes it. |
| **ShibaPet** | [fucknima/ShibaPet](https://github.com/fucknima/ShibaPet) (GPL-3.0) | Mugi shiba desktop pet in a transparent SpringBoard window: walk cycle, tap (hearts), double-tap (bark), long-press (Zzz), swipe up/left/right (jump / run), two-finger tap (spin). Sprites are served to SpringBoard from a loopback HTTP server. | One-shot overlay; re-running replaces the pet, respring removes it. |
| **Cylinder** (upstream Beta 9, 74 scripts + 9 Lua effects) | upstream Beta 9 (Cylinder from [vishalvinjapuri/ios-cylinder](https://github.com/vishalvinjapuri/ios-cylinder), Reed Weichler / Ryan Nair, MIT) | All of Cylinder's original page-swipe effects plus Cube, Inside Cube, Cylinder, Vortex, Flip, Wave, Spin, Scatter and Depth; effects can be combined, the choice screen has a live preview, and the baked CAAnimations run in SpringBoard on their own. | Applied once; runs in SpringBoard with no live loop; respring removes it. |
| **Cylinder Reborn** | [jaycetheog081-ux/SileoJailed](https://github.com/jaycetheog081-ux/SileoJailed) (L1ght original) | Live Home Screen page-transition engine (Cube, Page Turn, Fade, Zoom, Wave) writing `CATransform3D` + opacity onto each page layer. | 10 Hz live loop, keeps the session open while active. |
| **Dock 3D** | SileoJailed (L1ght original) | Perspective Dock transform applied to the Dock's icon list layer, re-applied so layout passes do not flatten it. | 10 Hz live loop. |
| **MobileGoose** | SileoJailed (L1ght original, after pixelomer's MobileGoose) | Transparent SpringBoard overlay walking a goose around the screen with random turns and HONK bubbles. | 10 Hz live loop. |

Each package has its Settings section (parameter sliders, Apply/Start and Stop
buttons). The buttons and the Installer queue drive the same scoped
`settings_run_pending_actions_for_keys` pipeline as every other Cyanide tweak.

## Built-in tools (Settings → System)

| Tool | Source project | What it does |
| --- | --- | --- |
| **Kernel Manager** | [7775747/ios-kernel-manager](https://github.com/7775747/ios-kernel-manager) | Read-only self-test; process lookup (kernel PID hash table, no allproc walk); process detail (task / map / pmap / ucred dump / uid candidates / sandbox label); Grant Root (uid 0); Copy Sandbox Label; kernel memory read / write / pattern scan; VA → PA pmap walk; journal + Rollback All; read-only switch; module list + injection shell; policy profiles; log. |
| **Process Memory** | [yniu6921-cloud/yniu6921-Terminus](https://github.com/yniu6921-cloud/yniu6921-Terminus) (老KFD) | Attach a process (pid or name), read memory / C string / u64, write memory, VA → PA pmap walk, vm_map entries, main executable base (Mach-O `MH_EXECUTE` verified), dyld image lookup, all 16 KiB paged. Memory access uses Cyanide's session target primitive (`remote_read`/`remote_write`). |
| **Sileo Repo Browser** | [jaycetheog081-ux/SileoJailed](https://github.com/jaycetheog081-ux/SileoJailed) | Jailed, read-only Sileo-style repository browser: built-in Havoc / Chariz / Sileo Repo sources, custom HTTPS sources, `Packages` / `.gz` / `.bz2` and `dists/stable` layouts, package search and detail view. Installation is intentionally disabled. |

## Safety notes (learned on device)

- On SPTM/MTE kernels (iPhone 18 Pro Max, 24A446) the task zone element is
  `0x6d8` bytes: reading past it (`task + 0x6d8`) hits the next granule with a
  different MTE tag and panics with a tag check fault. The dyld probe only
  scans `task + 0 .. +0x6d7`.
- SPTM PAPT mappings are per-pmap: translating another process's VA to a PA
  and reading through a global `pa + delta` kernel alias does not work (it
  either faults or panics). Process memory access therefore goes through
  `remote_read` / `remote_write` of the active Duo target session; `translateVA`
  remains a pure VA → PA inspection.
- Failed socket-carrier reads (`recv` returning `EFAULT`) corrupt the socket
  queue accounting and panic later in `sbflush` on exit, so the plugins never
  issue a kernel read to an address that is not known mapped.

## On-device validation (iPhone 18 Pro Max `iPhone19,7`, iOS 27.0.1 `24A446`)

Hidden validation hooks used for the bring-up:

```
# full plugin self-test inside one normal Apply run
xcrun devicectl device process launch --device <UDID> --console \
  --terminate-existing com.jbjf.cyanide1 -- -CyanidePluginsSelfTest YES

# self-test + all plugin tweak packages applied through the normal pipeline
... -- -AutoRunKexploit YES -TerminusAutoRunTweaks YES \
        -SnowHelperEnabled YES -ShibaPetEnabled YES -CylinderEnabled YES \
        -CylinderEffect Cylinder -CylinderRebornEnabled YES -Dock3DEnabled YES \
        -MobileGooseEnabled YES
```

Logs are kept in `/Volumes/COW/27krw/cyanide-plugins-validation/`:
Beta 6 reference — `selftest-4.log` (`OVERALL PASS`), `pipeline-1.log`
(PLAN 8 stages, all five tweaks applied, live loops 144× with 0 failures).
Beta 7 — `selftest-beta7-1.log` (`OVERALL PASS`), `pipeline-beta7-1.log`
(PLAN 15 stages; upstream Cylinder applied "Cylinder is on" with 8784 keyframes
/ 409 animations; Snow Helper, ShibaPet, Cylinder Reborn, Dock 3D and
MobileGoose all applied; live loops 152–153 ticks with 0 failures; SIGTERM
cleanup exit code 0, no panic).
Beta 9 — `selftest-beta9-2.log` (`OVERALL PASS`: Kernel Manager 12 checks,
Process Memory main-exe `0x100d28000` Mach-O verified, all five tweak
self-tests, Sileo parser + Chariz network refresh 1373 packages; after the pass
the upstream Duo cleanup timed out and the device hit a watchdog reboot),
`pipeline-beta9-1.log` (PLAN 10 stages; upstream Cylinder "Cube is on" applied
with 17 animations; Snow Helper, ShibaPet, Cylinder Reborn, Dock 3D and
MobileGoose all applied; live loops 151–152 ticks with 0 failures; SIGTERM
cleanup exit code 0, no panic).
