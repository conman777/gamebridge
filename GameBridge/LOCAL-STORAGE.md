# Development data location

## Project source moved on 23 September 2026

The project root is now `/Users/conordart/Developer/coding-projects/gamebridge`.
Its `GameBridge/` directory contains the real app source and built preview;
the former source path in Documents is a compatibility symlink. The new root's
`work/` link and the app's existing `.build` link use the same local data described
below. No game, runtime or build-cache copy was made during this source move.
See `../folder-migration.json` for the verified file inventory.

The resident `work` directory and Swift `.build` directory were moved on 2026-09-14 to:

`/Users/conordart/Library/Application Support/GameBridge/Development/2026-09-06-cs2`

This location is outside iCloud Documents. Existing project `work` and `.build` paths are symbolic links to the local directories. Keep generated data, game copies, logs, downloads and build output under those paths. Do not recreate real data directories in Documents or copy the link targets into iCloud. The local root also links `GameBridge` back to the source directory so scripts resolving their own real paths still find the project source.

The coordinated move retained directory identities, metadata inventory counts and byte totals for 254,654 resident files (189,467,818,992 logical bytes). Hashes of both CS2 executables, the current engine, native Metal dylib and JIT source were unchanged. The existing engine's `--help` command and build-tool path resolution were checked after relocation. Finder shows the local directory without iCloud upload/error badges. This does not establish that iCloud's server-side quota or pending synchronization has updated.

See `local-storage-migration.json` for the receipt.

## Unresolved cloud-only files

Before relocation, 161 numbered files in the older Wine prefix were dataless iCloud placeholders, totalling 23,586,147 logical bytes. Reading them failed with macOS `Need authenticator`; Finder showed iCloud syncing paused and insufficient upload quota. Finder's Download Now did not materialize them.

An attempted same-volume move of these placeholders into `icloud-recovery` initially returned success and preserved inode identities, but the placeholders subsequently disappeared from those destination paths. No file contents were obtained, and their remote availability is unverified. The recovery directory currently contains a name/size/inode manifest and empty directory structure, **not a verified backup of these files**. The corresponding local prefix paths remain dangling links reserved for recovery. 159 of the 161 names have an existing unnumbered regular file beside them, but identical contents have not been established.

Do not claim that these 161 files are recovered or that all original files were preserved. Recover the exact files through iCloud once downloads are available, using `../icloud-recovery/pending-files.json`; do not substitute unnumbered files or fabricated contents. The original game-starting goal remains active, but development agents were paused during relocation.
