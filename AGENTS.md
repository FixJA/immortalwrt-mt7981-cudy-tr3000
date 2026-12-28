# AGENTS.md

This repo is a **build harness**, not the ImmortalWrt source. It clones the
upstream source tree (`padavanonly/immortalwrt-mt798x-6.6`, branch
`openwrt-24.10-6.6`) into `openwrt/` at build time and mutates it with shell
hooks to produce firmware for the **Cudy TR3000** (MediaTek MT7981B / filogic).

There is no test, lint, typecheck, or codegen step. "Building" is the only
verification.

## Source of truth vs. build output

- `openwrt/` is **gitignored and regenerated** by every build. Never edit files
  under it to change the product — changes will be wiped on the next clone.
- The real product inputs live in the overlay:
  - `config/{256m,128m,128muboot}.config` — device configs
  - `diy-part1.sh`, `diy-part2.sh` — build hooks that patch the cloned tree
  - `package/luci-compat-keep/` — local meta-package copied in by `diy-part1.sh`
- `.ccache/`, `firmware_collection/`, `dl/` are also gitignored build artifacts.

## The two DIY hooks — order is load-bearing

P3TERX Actions-OpenWrt pattern. Both run inside the cloned `openwrt/` tree:

1. `diy-part1.sh` — runs **before** `./scripts/feeds update -a`. Clones
   third-party packages (aurora theme, bandix, tailscale, …) and copies the
   local `luci-compat-keep` package into the tree.
2. `./scripts/feeds update -a && ./scripts/feeds install -a`
3. `diy-part2.sh` — runs **after** feeds install. Patches `image.mk` (date in
   filenames), replaces `feeds/packages/lang/golang` with `sbwml`'s `27.x`
   branch (required by openwrt-tailscale), sets `ci-llvm=false` in the rust
   feed, downloads `upx`, and writes opkg custom-feeds + signing keys for
   tailscale into `files/etc/opkg/`.

The golang/rust/upx hacks in `diy-part2.sh` look like cruft but are
**required** — removing them breaks tailscale and the rust toolchain.

## Building

### Locally — `build-local.sh`

Designed for `toolbox enter openwrt` (Ubuntu). Builds **only the 256M variant**
(`config/256m.config` is hardcoded) — it is not full CI coverage.

```bash
./build-local.sh                 # full run: apt deps → clone → feeds → build → collect
SKIP_APT=1   ./build-local.sh    # skip dependency install
SKIP_FETCH=1 ./build-local.sh    # skip feeds update/install (reuse existing openwrt/)
REPO_COMMIT=<hash> ./build-local.sh   # pin upstream source to a specific commit
```

Non-obvious but intentional things in `build-local.sh` — do not "fix":
- `export GITHUB_WORKSPACE="$WORKSPACE"` — the diy scripts reference
  `$GITHUB_WORKSPACE`, so the same scripts work locally and in CI.
- `sed -i "s|^CONFIG_CCACHE_DIR=.*|…|$CCACHE_DIR|"` — the committed configs
  hardcode `CONFIG_CCACHE_DIR=/workdir/.ccache` (a CI path). Without this
  rewrite, local builds fail with `Failed to create directory … Permission
  denied`.

Build retry convention (also used by CI): multi-threaded with ccache first,
then `make -j1 V=s` on failure. `V=s` is the verbose retry — use it to see real
errors.

Artifacts: `*squashfs-sysupgrade.bin` under `openwrt/bin/targets/`, copied to
`firmware_collection/`.

### In CI — `.github/workflows/`

- `openwrt-builder.yml` — `workflow_dispatch` with `device` ∈
  {`256M`, `128M`, `128M-Ubootmod`, `all`}. With `ssh: true` (and device ≠
  `all`) it opens an tmate SSH session for `make menuconfig`, then **commits the
  resulting `.config` back to the chosen `config/*.config`** on the current
  branch. This is the intended way to regenerate the huge config files.
- `update-checker.yml` — monthly cron; on new upstream commit, triggers the
  builder via `repository_dispatch` (`"Source Code Update"`), building `all`.
- `uboot-builder.yml` — **separate product**: builds DHCP U-Boot from a
  *different* upstream (`weekdaycare/bl-mt798x-dhcpd`), manual dispatch only.
  Two board variants: `cudy_tr3000-v1-256mb` (single layout) and
  `cudy_tr3000-v1` (multi-layout / 128M triple-partition).

## Config files

`config/*.config` are ~350 KB / 9000-line `make defconfig` outputs
(`# Automatically generated file; DO NOT EDIT.`). Hand-editing is fragile.
Regenerate via the `ssh: true` menuconfig workflow, or locally:
`cp config/<dev>.config openwrt/.config && cd openwrt && make defconfig`, then
copy `.config` back.

Variants:
- `256m.config` — 256 MB flash, single-partition U-Boot (what `build-local.sh`
  produces).
- `128m.config` — 128 MB flash, factory layout.
- `128muboot.config` — 128 MB flash, ubootmod layout. To switch from the
  default 112 MB UBI to 122 MB, uncomment the `sed` on
  `mt7981b-cudy-tr3000-v1-ubootmod.dts` line in `diy-part2.sh` (see README).

## Conventions

- Shell scripts and CI step names are bilingual (Chinese + emoji); preserve
  existing style when editing.
- The config filename ↔ device-choice mapping (`256M`→`256m.config`,
  `128M-Ubootmod`→`128muboot.config`) is hardcoded in both the CI workflow and
  `build-local.sh` — keep them in sync when adding a variant.
- `package/luci-compat-keep` exists only to stop `luci-compat` (an OpenClash
  dependency) from being garbage-collected on app updates; don't repurpose it.
