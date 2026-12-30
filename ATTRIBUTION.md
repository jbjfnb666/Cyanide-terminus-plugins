# Attribution and derivative-work notice

This repository is a **modified version** of an existing open-source project.
It is not the original Cyanide-terminus repository.

## Upstream base

- **Project**: Cyanide-terminus / Cyanide (Terminus-based iOS 27 app)
- **Upstream maintainer**: Kolbicz and contributors — <https://github.com/kolbicz/Cyanide-terminus>
- **Original project lineage**: fork of `zeroxjf/cyanide` — <https://github.com/zeroxjf/cyanide>
- **Base version in this repository**: tag `beta-9`, version **2.0.11**, commit `15ee92889927cce72bc8b9a21b604f21584fe526` (2026-12-30)
- **Upstream license**: **AGPL-3.0** for Cyanide (see [`LICENSE`](LICENSE)); Terminus components remain under **GPL-3.0** (see `Cyanide/terminus/LICENSE-Terminus-GPL-3.0.txt`), with other third-party licenses documented in the upstream README and `LICENSE-*` files.

## Modifications in this repository

Modified by **jbjfnb666** (<https://github.com/jbjfnb666>) on top of the upstream Beta 9 / 2.0.11 base (the fork was first created on Beta 7 / 2.0.9 and then replayed onto Beta 9):

- Changed the bundle identifier to `com.jbjf.cyanide1` (extension `com.jbjf.cyanide1.controls`) and adapted the URL scheme / Info.plist / SceneDelegate to that identifier.
- Added hidden validation hooks (`-CyanidePluginsSelfTest YES`) and merged the built-in plugin suite into the Beta 9 settings and Installer flows.
- Kept upstream Beta 9's Cylinder implementation (which includes newer fixes from Cylinder-Reborn) alongside the plugin suite; the earlier Beta 7 fork synced the Cylinder source from [`vishalvinjapuri/ios-cylinder`](https://github.com/vishalvinjapuri/ios-cylinder).
- Added `PLUGINS.md`, `ATTRIBUTION.md` and the plugin self-test / validation notes.
- Added the built-in plugin implementations under `Cyanide/plugins/` (SnowHelper, ShibaPet, Cylinder Reborn, Dock 3D, MobileGoose, Kernel Manager, Process Memory, Sileo Repo Browser, and shared plugin utilities; upstream Cylinder lives under `Cyanide/tweaks/cylinder*` and `Cyanide/CylinderEffectsViewController.*`).

The original copyright notices and license files are retained. The modified work remains under **AGPL-3.0** (with the upstream GPL-3.0 components and third-party components noted below). Additional copies of upstream license texts are kept in [`third_party_licenses/`](third_party_licenses/).

## Third-party projects and attributions

All third-party code below was ported to or integrated with Cyanide's own kernel R/W and SpringBoard RemoteCall primitives; none of the plugins ships its own exploit chain.

| Component in this repository | Upstream project | Attribution / license |
| --- | --- | --- |
| **Cylinder** (`Cyanide/tweaks/cylinder*`, `CylinderEffectsViewController.*`, `CylinderScripts.json`, `cylinder_lua/`) | Upstream Cyanide-terminus Beta 9; originally from [`vishalvinjapuri/ios-cylinder`](https://github.com/vishalvinjapuri/ios-cylinder) — itself based on Cyanide; effects from Cylinder by Reed Weichler and Ryan Nair | MIT License for Cylinder (`Cyanide/LICENSE-Cylinder`); Lua 5.5.1 MIT (`Cyanide/LICENSE-Lua`); see upstream repositories for full notices |
| **Snow Helper** (`Cyanide/plugins/snowhelper.*`) | [`jiuyi155/SnowHelper`](https://github.com/jiuyi155/SnowHelper) | GPL-3.0 (per upstream header) |
| **ShibaPet** (`Cyanide/plugins/shibapet.*`, `Cyanide/plugins/resources/cy_shiba_*.png`) | [`fucknima/ShibaPet`](https://github.com/fucknima/ShibaPet) v3.1 | GPL-3.0 (per upstream header) |
| **Cylinder Reborn / Dock 3D / MobileGoose** (`Cyanide/plugins/cylinderreborn.*`, `dock3d.*`, `mobilegoose.*`) | [`jaycetheog081-ux/SileoJailed`](https://github.com/jaycetheog081-ux/SileoJailed) — L1ght originals; MobileGoose after pixelomer's MobileGoose | SileoJailed includes AGPL-3.0 (`LICENSE-L1ght`) and the Sileo Project license; see upstream for full notices |
| **Kernel Manager** (`Cyanide/plugins/kernelmanager.*`) | [`7775747/ios-kernel-manager`](https://github.com/7775747/ios-kernel-manager) | GPL-3.0 (per upstream header) |
| **Process Memory** (`Cyanide/plugins/procmem.*`) | [`yniu6921-cloud/yniu6921-Terminus`](https://github.com/yniu6921-cloud/yniu6921-Terminus) (老KFD) | Credit to the upstream author; no standalone license file was present in the fetched upstream snapshot |
| **Sileo Repo Browser** (`Cyanide/plugins/sileorepo.*`) | Concept based on SileoJailed / the Sileo Project repository browser; implemented natively for Cyanide as a read-only APT index browser | Credit to SileoJailed / Sileo Project; no package installation is implemented |

## Safety and scope

- Plugins reuse Cyanide's live Terminus kernel R/W session and SpringBoard RemoteCall session. They do not bundle or start a second exploit chain and do not call `krw_init` / `krw_deinit`.
- This repository is a research/educational modification provided **as-is**, without warranty. Modifying page tables, credentials, sandbox labels or kernel memory can crash or restart a device. See `PLUGINS.md` and `cyanide-plugins-validation/README.md` (in the development workspace) for tested scope and known limitations.
