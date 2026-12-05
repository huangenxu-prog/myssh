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
