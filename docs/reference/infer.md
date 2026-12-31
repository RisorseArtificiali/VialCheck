# Inspect artifact correspondence

Use `vialcheck mapping` to connect Blood source parameters to BIR slots
and WASM export parameters. This command supports the scalar ABI of
captures produced by the [Blood capture procedure](capture.md). It
also reports the observed BIR structure fields. It leaves WASM
linear-memory correspondence open when source-location evidence is absent.

Keep both artifacts and their capture receipt in the original capture
directory. Supply the compiler executable that produced the capture.
Use a request file inside the project directory. The following request selects the budget export.

```json
{
  "version": 1,
  "capture_directory": "capture/minimal",
  "source_directory": "source",
  "compiler": "/absolute/path/to/paired-blood",
  "package": "budget",
  "export_name": "consume",
  "use_source_order": true
}
```

The capture and source directories are relative to the project. Build
VialCheck and put `wasm-tools` on PATH. Use the same command for the
`minimal` and `production` captures.

```sh
vialcheck mapping inspect . mapping-request.json
vialcheck mapping unresolved . mapping-request.json
```

An `inferred` link has one candidate. Its evidence records a typed BIR
slot or a WASM parameter. VialCheck uses the exact build source, verified
capture and matching scalar type vectors before it uses source parameter
order. Set `use_source_order` to `false` to inspect the candidates without
that rule. Each affected link stays `unresolved`. Several candidates
can have the same scalar type.

To propose a repair, create a version 1 JSON object with the exact
`binding` object copied from the report, a `link_id` and a `candidate_id`
from that open link. Keep the patch inside the project. For example, an
external client can select `wasm:param:0` for `parameter:available:wasm`.

```sh
vialcheck mapping validate . mapping-request.json repair.json
```

Exit 0 returns the inspection result or accepts the candidate for the
current capture. Exit 1 rejects a stale or unknown repair. Exit 2 reports
invalid input or a tool failure. `release_eligible` stays false. Release
approval is a separate step.

Run the public fixture after building the paired capture compiler as
described in the capture guide. Set `CAPTURE_COMPILER`,
`CAPTURE_CLANG` and `CAPTURE_STD_STORE`.

```sh
bash tests/acceptance/infer/verify.sh
```
