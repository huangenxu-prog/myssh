# MySSH 3.0 / a-Shell integration — reproducibility gate

- MySSH base: 34bf5af42f5f87c612255201eeab5e09f2d79ea2 (2.1 Build 10).
- Upstream reference: https://github.com/holzschu/a-shell/tree/9d42fb6c7c12012274926a8eda7a29b3d3135c71
- This branch is experimental. The stable SSH implementation, UI, icon, color scheme, and three tabs remain unchanged.
- This first change is infrastructure only; no local shell, command, or full integration is delivered yet.

## Scope and constraints
Preserve the existing SSH and SFTP features. Add an explicit local terminal entry inside the existing terminal area, with a clear local/remote distinction. Never execute remote drafts locally automatically or vice versa. No Face ID, server grouping, SSH config import, or dedicated port-forward/Mosh feature. Preserve prior eight-feature 2.2 scope. Upstream commands and optional services must be assessed individually; command-level capability and UI features are not identical. Do not enable any listening server by default.

## Reproducibility
Use the upstream pinned CI driver on a separate checkout. Build the public noPython device target; attempt to prepare the full device target's dependency inputs to enumerate missing or incompatible archives. The full target's successful preparation is not a successful build. Do not copy an App Store binary. Verify binary architecture, checksums, source origin and component license notices. The upstream README documents missing Python and additional frameworks, a patched Fortran toolchain, and submodule limitations. Recheck actual framework pins and availability instead of assuming every listed framework is unavailable.

## Integration gates
1. Reproduce upstream build and inventory full dependencies. Resolve gaps with authorized public sources or reproducible builds.
2. Adapt ios_system and upstream session/terminal bridges; isolate local shell state and files, avoid leaking SSH credentials into shell environment or exported data. Audit same-process access and do not claim sandbox isolation between modules. Explicitly review whether app-group and keychain entitlements allow undesired access.
3. Validate native commands, ssh/scp/sftp, Python/Lua/JS/Perl, vim, clang/WASM, package management, file bookmarks, Shortcuts, TeX, native and optional upstream tools. Record supported/unsupported per command and component; compare to the intended upstream release, not a marketing list.
4. Add an explicit local entry with visual parity; keep current three tabs, toolbar glyphs and remote workflows. No fake commands.
5. Run upstream checks, real SSH integration tests, device runtime checks and a regression matrix; build MySSH IPA only after integration passes. Unsigned upstream build is not runtime verification and not a MySSH IPA.

## License and security
Main a-Shell project is BSD-3-Clause; preserve notices and audit each dependency independently. Review App Store rules and downloaded/interpreted code constraints separately. Verify maintainability and signing requirements. Do not modify main or stability/2.1 in this pilot.

## Pilot round 1 — verified 2026-12-05
Run 47491543373: noPython staging verified 37 framework inputs; full preparation verified 622 required inputs. noPython stopped at SwiftTerm checkout: f0357c2216e062312176b38d795d494fca6a283d not available in the configured holzschu fork. GitHub also did not resolve that revision in demrom or migueldeicaza forks. The preceding upstream a-Shell commit 1450910a13a464dc27f2e7a653b925d51b861582 pins 138aba4ac90c434ed05328a30f64a93070464c80, which resolves in holzschu/SwiftTerm and demrom/SwiftTerm. Round 2 replaces only the unavailable gitlink in the temporary upstream checkout, then attempts both device builds. This is a compatibility experiment, not exact reproduction of current master. No MySSH UI or production source changes.

## Pilot round 2 and 3
Run 47492447244 successfully fetched the replacement SwiftTerm and verified all 622 full target inputs again, then failed compiling ContentView.swift (opensLinksOnTap and activateLink unavailable in preceding pin). Compared holzschu/SwiftTerm 138aba4... to 6cc998574dffaa79596f999da222adc62fe4fe6f: ahead by five commits, behind by zero, including link taps PR #6 and Korean keyboard fix PR #7. Both API declarations were verified in iOSTerminalView.swift at the newer pin. Round 3 uses this available descendant without removing link features. Still an adjusted upstream build, not exact current master.

## MySSH shortcut design revision
The user approved three tabs: Servers | Remote | Local. The shortcut tab is transitional only and must be replaced by the real local terminal, not a placeholder. The remote lightning button now opens a three-column popover with up to 18 items. Existing overflow is paginated rather than deleted. Original v2 data remains untouched; v3 preserves legacy host bindings and stable built-in identifiers. Long press edit/delete/reorder and an add cell replace separate search/category management. The local catalog must be separate and must never inherit remote commands automatically. No IPA is packaged during this intermediate work.

## Hybrid compile experiment
The full upstream target remains the host for ios_system, all native frameworks, Python, WebAssembly, original scene lifecycle and its terminal instance. A staging script copies MySSH Swift sources into a disposable upstream checkout, excludes MySSHApp's second application entry point, embeds the existing local view in MySSH's three-tab root, and adds the Citadel product to the full target. No placeholder local shell. The original a-Shell app bundle identity remains in the compile experiment; it is not an installable MySSH replacement. Confirm credential access isolation limits (same process), local vs remote focus, app group/Shortcuts and identity migration, original icon resources, duplicate symbol/link issues, full command runtime and size before packaging. No current production source or icon changes. User noted 2–3 GB installed size; measure full app contents, compressed IPA and runtime-expanded files separately, do not remove features to reduce size without permission.

## Full upstream build and hybrid round 1
Run 47493532931: full a-Shell ARM64 device build succeeded (622 validated inputs, 1.5G uncompressed app; upstream Python packaging checks passed); noPython also succeeded (165M). Run 47494087558: hybrid source staging and Xcode project modification passed, then Clang rejected conflicting definitions of evp_cipher_ctx_st in CCryptoBoringSSL (swift-crypto 3.15.1, includes poisoned member) and CNIOBoringSSL (swift-nio-ssl 2.37.8, no poisoned member). Compile experiment applies a version-guarded mechanical rename of the C struct tag in swift-crypto sources, verifying the reverse substitution reproduces original files. No field layout or algorithm changes, no ODR diagnostic suppression. This is not yet an approved production crypto patch; review upstream fixes, package integrity and actual cryptographic/SSH regression tests before release. If resolution changes versions or checkout is reset, fail/diagnose instead of claiming success. No IPA.
