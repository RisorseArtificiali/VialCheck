# Cached runs and proofs

The standalone CLI reuses an unchanged run and an independent function proof
after restarting. The cache is persistent disk storage under
`PROJECT/.vialcheck/cache/entries/KEY`, one directory per entry holding
`entry.json` (metadata and scope) and `payload.json` (the retained result).

## What is cached

- **Artifact** (`kind: "artifact"`): the complete result of a native or
  delegated build run. The key covers the validated capture identity, the
  compiler and standard-store digests, the compatibility fingerprint, and the
  profile.
- **Obligation** (`kind: "obligation"`): an individual checked function proof
  from `vialcheck proof check`. The key covers the obligation report digest,
  the specification digest, the goal, statement, proof symbol, mode,
  assistance, the proof digest, the Lean binary digest, and the declared
  limits.

Both keys also cover a cache logic version constant, so a change to how
results are derived invalidates every prior entry. A run is reused only when
the whole claim matches; a changed specification, different limits, or another
Lean binary produce a different key and never hit.

## Reuse

An unchanged `vialcheck` verify or build re-serves the retained artifact
result in a new process and reports `"mode": "cache"` in the build report. The
receipt, the artifact pair and the identity are still validated first, so the
reused report always reflects the current capture. `--no-build` keeps its
`reuse` mode and `build --rebuild` bypasses the cache.

An unchanged `vialcheck proof check` re-serves the retained receipt without
starting the Lean driver. Only checked receipts are published; rejected and
invalid outcomes are never cached. The receipt is byte-equivalent to a driver
run, so consumers need no cache awareness.

## Publication protocol

Producers stage the payload and metadata in a temporary directory, validate
the staged pair, and publish with an atomic rename. A competing producer that
loses the rename adopts the winner's complete entry; a destination that is
corrupt or partial is invalidated and republished. A lookup that finds an
undecodable entry or a payload whose digest does not match the metadata never
yields a hit and removes the entry, so the next producer can republish the
key. The scope of each reused result stays visible through the report below;
a retained payload whose claim does not match the validated current state is
rejected and invalidated.

## Cache report

`vialcheck cache report [--project PATH]` prints the report contract in
[schemas/cache-v1.json](../../schemas/cache-v1.json):

```json
{
  "schema_version": 1,
  "project": "/tmp/work/project",
  "entries": [
    {
      "key": "40991b053882a24d0068e5a60dc581a46b0685bb1a8ca96df7c79769a34f3fc0",
      "kind": "artifact",
      "valid": true,
      "payload_sha256": "3bfede476386f9af11f6ec742251891f5480079fcc83cb7cb4a8500b1a0eb44b",
      "scope": {
        "identity": "6df5b2f94442380a0580291d63faafb4292bb6f92034aaf0a75f4d591d91b9d1",
        "compiler_digest": "fa7f7c334e97cf657986c198718cecf636a4bb90b1fbc9271df3ea8f6e77e69c",
        "store_digest": "db986c90a24a1ee6f95e71e78b7f060e0e0d35a496b9cca9df4536d104f8e441",
        "compatibility": "0f889d59d19892422ec9612b1e6a603ea6d62a56f48a5f4bdf3a352c94b99ac5",
        "profile": "development",
        "capture_profile": "minimal"
      }
    }
  ],
  "counts": {"artifact": 1, "obligation": 0, "invalid": 0}
}
```

`kind` distinguishes a complete artifact result from a reused individual
obligation. `counts` reflects valid entries only; invalid entries stay listed
with `"valid": false` until a producer republishes or the storage is cleared.

## Transitive invalidation

Cached obligations bind to their dependency closures; an indirect premise
edit invalidates every dependent proof and preserves disjoint evidence.
See [invalidate.md](invalidate.md) for the dependency graph, the chain
explanations and the conservative unknown-scope behavior.

## Limits

- Entries are retained per project and never evicted by this issue; clearing
  storage (`rm -rf PROJECT/.vialcheck/cache`) always yields a clean rerun.
- A writer terminated at any point never leaves an entry that yields a hit;
  a mid-publication kill leaves either the previous state or a complete
  entry.
- The embedded tactic assets are bound by the cache logic version rather than
  by a content digest; bumping that constant invalidates obligation entries
  when the driver changes.
- The artifact key rides on the receipt's validated manifest identity, so an
  entry exists only for a capture that still validates against the current
  sources.

## Run the cache acceptance test

Run this test with absolute paths to the paired compiler, its store, Clang,
and Lean, following the tool preparation in
[capture.md](capture.md) and [tactics.md](tactics.md).

    tests/acceptance/cache/verify.sh COMPILER STORE CLANG LEAN

The test builds the CLI, reuses an unchanged run and an individual proof
across process restarts, and exercises the negative controls: corrupt
digests, partial writes, forged claims, competing producers, terminated
writers and a clean-storage rerun.
