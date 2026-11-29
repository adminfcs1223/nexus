# Nexus TEST environment

A second, separate Nexus for development and acceptance testing. Real Nexus code, fictional pallets. No keys in this file.

| | TEST | LIVE (for comparison only) |
|---|---|---|
| Supabase project | `nexus-test` (`avpoccnvjcavdzrebtpe`) | `nexus-staging` (`ankoqruedjujyefhrmtw`), which despite its name holds the real floor |
| Service address | `https://avpoccnvjcavdzrebtpe.supabase.co/functions/v1/nexus` | `https://ankoqruedjujyefhrmtw.supabase.co/functions/v1/nexus` |
| Floor | `HILLSBOROUGH-TEST` (`test: true`) | `HILLSBOROUGH` |
| Map | version 5, 70 locations, checksum `91d76cdefd051ca8d4f4a45c425b98cd404e05b077816eb9b4e14252f872b191` | the same |
| Response header | `x-nexus-environment: test` | none |

Separate database, service, keys, journal and occupancy. A test key exists only in the test database and a live key only in
the live one, so neither works at the other address. API version, calls and answers are the same (`STAGE2-ZONE-CONTRACT.md`,
`PRODUCTION-CONNECTION.md`), with one difference by design of the engine: a test floor does not ask for
`confirmed_empty` / `confirmed_by` on a numbered position (sending them is accepted). `zone_status` for `RCV-OUT` is required as on the live floor.
The database also holds a floor row named `HILLSBOROUGH`: an empty, locked reference with no keys; nothing can be moved on it.

## Built from
`001`–`005`, `007`, `010`–`014` (what the live database runs), then `staging/01_test_floor.sql`, `02_ops.sql`,
`03_acceptance.sql`, `00_lockdown.sql`; service = `service/handler.mjs` + `service/site.mjs` with `staging/index.ts`.
The website view is off (no sign-in service configured), so the test environment does not depend on any live login.

## Operations (SQL editor of the `nexus-test` project; none of these exist in the live database)
| Need | Statement |
|---|---|
| Issue a key (shown once) | `select staging_ops.issue_key('SHIPBAY', 'shipbay-dev-bridge');` |
| Replace a key | `select staging_ops.rotate_key('SHIPBAY', 'shipbay-dev-bridge');` |
| Switch a key off | `select staging_ops.revoke_key('shipbay-dev-bridge');` |
| List keys (no values) | `select staging_ops.keys();` |
| What stands where | `select staging_ops.occupancy();` |
| Movement journal, refusals included | `select staging_ops.journal(100);` |
| Empty the floor | `select staging_ops.reset_floor('RESET HILLSBOROUGH-TEST');` |
| Stop / start movements | `select staging_ops.movements(false, 'why');` / `select staging_ops.movements(true, 'why');` |
| Acceptance run (28 checks over the service address) | `select staging_ops.acceptance_prepare();` then `select staging_ops.acceptance_run('<service address>');` then `select staging_ops.acceptance_closed('<service address>');` |

Keys are for a company (`SOULED` or `SHIPBAY`), read + move, bound to `HILLSBOROUGH-TEST`. Request errors are in the project's Edge Function logs.
Full shutdown: pause the `nexus-test` project in Supabase.
