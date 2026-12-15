# Copilot session metadata cache

## Objective and scope

Reduce repeated Copilot session lookup time while choosing the same conversation
as a fresh metadata scan. This is a **systemic** change because launches share
disposable persisted metadata. It does not change authentication or authority.

The supported caller is the deterministic `bin/agent` launcher. It already owns
workspace selection, retired-session filtering, and command construction. Extend
that embedded Python selector rather than adding another service or executable.
The user approved an incremental cache and required implementation after design.

Non-goals: keychain changes, permission changes, a watcher or daemon, a new session
database, changing Copilot's metadata format, caching a winning session ID,
changing other backends, full-scan coalescing, or a new public CLI option.

## Evidence and decisions

The decision packet is `cache-v1-decisions.json`, revision
`cache-v1-evidence-1`, in the implementation session's evidence directory:
`/Users/dfrysinger/.copilot/session-state/dea124da-8a4b-4dd2-b63a-8827ba7c4c68/files/`.
It retains the exact user decisions and architecture-neutral measurements.
The latest instruction is: "great build it out as a v1".
The earlier instruction defers keychain work explicitly.

The existing SQLite index was inspected, not assumed unsuitable. It lacks
`summary_count`, omitted 1,732 filesystem records at observation, and contained
stale timestamps. Filesystem metadata remains the selection source. Reading
about 20,000 files took 1.5 to 14.7 seconds in successive observations; checking
their file attributes took 0.5 to 0.7 seconds. These are measurements, not a
guaranteed latency or capacity ceiling.

## Constraints and revisit conditions

| Constraint | Provenance and protected outcome | Revisit when |
|---|---|---|
| Preserve ranking, ties, retirement and fallback | Existing `bin/agent` behavior; a speed improvement must not resume a different conversation on stable input | User explicitly requests different selection semantics |
| Verify current directory membership and each metadata file on every lookup | `/new`, rotations and other terminals can change the latest session independently | Copilot provides a demonstrated complete and fresh native index |
| No keychain or permission changes | Explicit user scope; preserve unrelated authentication behavior | User requests that separate work |
| Atomically publish cache and launcher files | Hotel and Mike are observed concurrent callers; a prior in-place Bash edit broke a waiting invocation | Installation or cache ownership changes |
| Keep the cache disposable | Cache storage can be damaged, absent or unwritable; launches must still work | An independently justified authoritative state requirement appears |

Eight workers and approximately two-second progress reports are inherited tuning,
not policy limits. Keep them to avoid unrelated tuning; adjust only on measured
evidence. A one-time retry for an unstable read limits waiting, not allowed input.

## Data flow

1. Existing tmux attachment remains before session discovery.
2. Read the workspace retirement list afresh. Its errors retain existing behavior.
3. Enumerate sorted, immediate, nonhidden session directories.
4. Load `${XDG_CACHE_HOME:-$HOME/.cache}/remote-agent-stack/copilot-sessions-v1.json`.
   Validate the complete cache structure, version, and absolute session root.
   Missing, malformed, incompatible, or unreadable cache means an empty cache.
5. In the existing eight-reader pool, stat each `workspace.yaml`. Compare device,
   inode, size, nanosecond modification time and nanosecond change time with its
   cached signature. Reuse metadata only when the signature matches.
6. For a miss, parse the existing four fields without filtering by workspace.
   Stat before and after reading. If they differ, repeat once. If instability
   persists, abandon cache publication for this invocation and run the original
   uncached selector with its existing selection and error behavior. Never
   persist the unstable read.
   Missing, inaccessible, or directory-valued metadata is skipped as before.
   Do not retain a cached entry for a skipped or unstable file.
7. Apply the existing workspace, retirement and rank logic to the resulting
   metadata in directory order. Keep the shell's deterministic UUID fallback
   only for successful selection with no eligible session.
8. If entries changed, write a complete replacement cache to a private temporary
   file beside the destination, then rename atomically. Cache load/write errors
   are nonfatal and reported on stderr. Unchanged snapshots need no rewrite.
   The cache stores only directory names, signatures and the four metadata fields.
9. Print progress and counts of reused/read/skipped entries to stderr; stdout
   remains only the selected session ID. Continue existing launch behavior.

The cache has a version and root plus entries keyed by directory basename.
Each entry holds a signature and a dictionary whose allowed keys are `cwd`,
`id`, `updated_at`, and `summary_count`, with string values. Reject malformed
structure rather than guessing how to interpret it. Create cache directories
privately and temporary files with mode 0600. Do not read conversation events.

## Concurrency and consistency

Two launchers may read the same old cache and publish in either order. Unique
temporary files and atomic replacement prevent partial JSON. No lock, TTL or
shared in-progress scan is needed: every reader checks current file signatures,
so an older publication only causes extra reads on the next invocation.

The filesystem scan is not a transaction over Copilot's writers. A directory
created after enumeration or a file changed after its check can be picked up
on the next launch, as with the existing scan. Do not claim a globally atomic
snapshot. Bracketed reads prevent persisting bytes under a signature that does
not describe them. Persistent mutation falls back to the existing uncached scan;
an active file in another workspace must not prevent launching this workspace.

## Failure decisions

| Producer state | Result and dependency |
|---|---|
| Existing tmux session | Attach; no cache dependency |
| Cache absent/corrupt/wrong root/wrong version | Read current metadata; no stale winner |
| Cache storage unwritable or publication fails | Use this invocation's fresh selection, report uncached operation |
| File unchanged | Reuse validated metadata |
| New or changed file | Read and refresh its metadata |
| Deleted/unreadable/non-file metadata | Skip and drop its cache entry |
| File changes during read then settles | Retry and use the stable read |
| File keeps changing during retry | No cache publication; use original uncached selection and error behavior |
| Directory enumeration or unexpected metadata I/O fails | Preserve failure rather than treating unknown as empty |
| No eligible metadata after a successful scan | Existing deterministic UUID fallback |
| Concurrent publisher finishes last with older entries | Next lookup revalidates; no correctness dependence on publication order |

## Acceptance and check contract

| Claim | Setup and expected signal | Failure meaning |
|---|---|---|
| Selection compatibility | Run existing ranking, exact-cwd, retirement, missing-file and tie fixtures through the launcher before and after caching; IDs match | Cache changed conversation choice |
| Incremental refresh | Warm cache, then create, change, replace with same-size/restored-mtime, delete and move metadata to another workspace; next lookup selects current eligible winner | A stale cache entry is authoritative |
| Retirement freshness | Change only retirement list after a warm run; next launch excludes that ID | Retirement was improperly cached |
| Recovery | Missing cache, malformed JSON/shape, wrong version/root and unwritable cache path all select the same ID as a fresh scan | Disposable state blocks or misdirects launch |
| Stable read | Deterministically change file between initial stat/read/final stat; settled retry selects new content; persistent unrelated mutation uses uncached selection for a stable eligible session and does not publish cache | Incoherent content was persisted or cache introduced a new launch blocker |
| Concurrent publication | Overlap two selectors against one cache, including an older writer finishing last; resulting JSON is complete and next lookup matches fresh files | Publication introduced stale selection or partial state |
| Warm efficiency | On stable fixtures, next run reads zero metadata files; on real session corpus measure cold and warm runs, compare winners to unchanged baseline | Work was not avoided or choice changed |
| Installed identity | Stage outside the active inode, syntax-check, atomically replace and verify bytes through installed symlink | Reviewed bytes are not what launches execute |

Use the existing shell launcher harness for wiring and behavior, and focused
Python stdlib tests for deterministic file-change interleavings where needed.
No security-bypass flags are needed for these new checks. Live acceptance runs
the exact candidate's selector against real session metadata and real temporary
filesystem fixtures; the downstream Copilot model, keychain and tmux interaction
are unchanged and are not claims of this feature. Preserve stderr, stdout,
candidate identity, cache state and wall timings as evidence. No graphical
acceptance or walkthrough video is required.

## Migration and rollback

The first run builds the cache without altering session metadata. Delete only
the named JSON cache to rebuild it. A format change uses a new version or rejects
the old format. Rolling back the launcher ignores the disposable cache. Preserve
the pre-change launcher bytes and use atomic replacement for installation and
rollback. No session directory, event log, retirement list or keychain is changed.

## Reframe gate

`CLEAR`: the independent two-pass challenge approved this exact architecture
after narrowing persistent-mutation handling to the existing uncached behavior.
Its record is `cache-v1-challenge.json` beside the decision packet.
Normal design review must still complete before implementation.
Reopen if preserving correctness requires a daemon,
lock service, native index dependency, changed ranking, or keychain change;
compare removing that mechanism before adding another component.

The constraints protect selection compatibility and the user's excluded scope.
The smallest supported design is a disposable per-file cache inside the
existing selector. No daemon, lock service, ranking change or native index
dependency remains. No current revisit condition is met.

## Definition of Done: Incremental session cache

- Reviewed design and current constraint gate permit the exact implementation.
- Installed launcher reuses unchanged metadata and refreshes changed/new/deleted
  entries without changing stable-input session selection.
- Focused checks cover selection, recovery, concurrency and unstable reads.
- Live candidate receipts establish correct real-file selection and measured
  cold/warm behavior; final bytes match the candidate used for acceptance.
- Implementation review has no unresolved in-scope blocking findings.
- Troubleshooting describes cache recovery and progress; keychain and unrelated
  dirty changes remain untouched.
- Both unattended reminders are stopped after verified completion.
