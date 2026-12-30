# VialCheck Configuration Guide

## What this configures

VialCheck reads a TOML file to choose a frontend and optional named profiles.
The file is optional. Bare `vialcheck` selects development when no project choice is made.

## Quick start

Run `vialcheck` to use the default development path.
Run `vialcheck verify` to check the current project.
Run `vialcheck config show` to print the effective configuration.

## Commands

- `vialcheck`
- `vialcheck verify`
- `vialcheck config show`
- `vialcheck config show --config alt.toml`
- `vialcheck config show --release`
- `vialcheck init --project DIR --preview`
- `vialcheck init --project DIR --yes`
- `vialcheck validate wasm PATH`

## Config file

Example TOML:

```toml
profile = "team"
[profiles.team]
```

The top-level `profile` selects a named profile. Each `[profiles.NAME]` table is a named profile.

## Precedence

Config options override file settings.
File settings override discovery.

## Discovery

Discovery uses `package.blood` or `Cargo.toml`.
If both exist and no explicit frontend is given, discovery is ambiguous.

## Init

`vialcheck init --project DIR --preview` previews project setup.
`vialcheck init --project DIR --yes` applies project setup.
Existing files are retained during init.

## Validation

`vialcheck validate wasm PATH` uses legacy validation through `wasm-tools`.
Runtime replay and proof are not part of this work.

## Dependency note

The first online build can populate the locked official Blood TOML dependency.
The same pinned cache can be used offline.
