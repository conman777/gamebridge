# Experimental file mapping support

This slice implements process-local section handles and shared guest-memory views for the independent WIE runtime. It is a startup prerequisite, not evidence that CS2 starts or renders correctly. No original game files, Steam account state, Wine or CrossOver are modified.

Supported scope:

- `CreateFileMappingA/W`: zero-filled pagefile sections with explicit nonzero size; file-backed read-only sections using the file's current bytes; `PAGE_READONLY` and `PAGE_READWRITE` (pagefile only), with default commitment or `SEC_COMMIT`.
- `MapViewOfFile`: distinct guest addresses backed by the same section storage, offsets aligned to Windows' 64 KiB allocation granularity, exact logical bounds, 4 KiB guest-page rounding, independent software view protections and `MEM_MAPPED` query metadata.
- `UnmapViewOfFile`: exact live view bases only. Handles and views independently retain the section. A named section remains discoverable while a view retains it.
- `OpenFileMappingA/W` and mapping-specific `DuplicateHandle`: independent read/write grants around one section; no writable-view escalation from a read-only handle. Duplicate's close-source flag is applied even on later failure. Only current-process pseudohandles and non-inheritable duplicates are supported.
- Case-sensitive process-local names and shared object-type collision detection. `Local\\` is treated as this process namespace; `Global\\` is explicitly unsupported.

Unsupported requests return errors: writable file sections/writeback, copy-on-write, executable or image sections, reserved/large-page sections, security attributes, handle inheritance, cross-process/global names, and backing allocations larger than 512 MiB. File-backed storage is populated into one retained shared memory object, not a native live disk mapping. Current open-file metadata does not retain the original granted access mask; complete Windows file-access compatibility is therefore not claimed. This version cannot model changes to the file by other processes or reopen-by-file-identity semantics. DuplicateHandle's legacy NULL output and access-right expansion are unsupported.

The actual CS2 trace at `work/gamebridge-pe-lab/cs2-startup/runs/20260914T170225.010488Z/startup.log` requested three unnamed, read-only, whole-file sections for signature files of 10753, 1473 and 2373 bytes. Those calls were recorded before this implementation, when the diagnostic returned failure. Passing them must be verified in a subsequent parent-coordinated startup run.

## Observable control

`file_mapping.c` is authored test code. `build-file-mapping.py` builds `work/gamebridge-pe-lab/fixtures/file_mapping.exe` without running a game. The control checks bidirectional alias visibility, a nonzero offset view, per-view protection and query type, handle/view lifetime, names and collisions, bounds, duplicate access restrictions, and read-only file contents after closing the source handle. It also asserts explicit failure for selected unsupported operations. Compilation passed. Parent-coordinated runtime results at `work/gamebridge-pe-lab/results/20260914T173528.262217Z/probes.json` pass this control on both JIT and iced; the full core suite passes 32/32. This fixture evidence does not establish successful real-CS2 initialization.

Contracts were checked against Microsoft documentation: [CreateFileMapping](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-createfilemappinga), [MapViewOfFile](https://learn.microsoft.com/en-us/windows/win32/api/memoryapi/nf-memoryapi-mapviewoffile), [UnmapViewOfFile](https://learn.microsoft.com/en-us/windows/win32/api/memoryapi/nf-memoryapi-unmapviewoffile), and [DuplicateHandle](https://learn.microsoft.com/en-us/windows/win32/api/handleapi/nf-handleapi-duplicatehandle). Implementation changes remain under the upstream WIE repository license; no Microsoft or game source was copied.
