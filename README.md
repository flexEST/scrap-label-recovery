# Scrap Label Recovery

Reconcile unlabeled filament spools in a print farm using weighed remnants and job-depletion records. This offline audit suggests a spool ID only when every feasible one-to-one assignment agrees. It never updates inventory or prints labels.

## Run

Requires Perl 5 with core modules JSON::PP and Getopt::Long; no installation of third-party modules. From this directory:

```sh
perl recover.pl examples/print-room.json
perl recover.pl --strict examples/print-room.json
prove t
```

The sample's two PLA remnants resolve to distinct IDs: tray 1 fits A1 and B2 locally, but only B2 can fit tray 2. Tray 3 matches two PETG spools, so it stays ambiguous; tray 4 has no match because the weight belongs to an empty spool. The duplicate print-job record is counted once. Strict mode exits 1 for this sample; without strict mode a valid audit exits 0. Bad input exits 2 without a report.

## Input

One JSON object, maximum 2 MiB. All weights are integer grams. IDs and material codes are case-sensitive identifiers of 1–64 ASCII letters, digits, dots, underscores and hyphens, beginning with a letter or digit.

- `tolerance_g`: optional inclusive scale/rounding allowance, defaults to 3. Use a tolerance calibrated for the scale and expected usage variance.
- `spools`: up to 24 ledger entries. Each has unique `id`, `material`, `opening_net_g` (filament only) and `tare_g` (empty spool). Provide a consistent opening checkpoint.
- `usage`: up to 5,000 rows with `event_id`, `spool_id` and `used_g` counting consumption since that checkpoint. Exact repeats are counted once; conflicting replays, unknown spools, and overdrafts are invalid.
- `observations`: up to 24 physical spools, each recorded exactly once with unique temporary `id`, measured `gross_g`, and optional `material` when independently known. Include only unidentified spools expected to exist in the ledger. Do not give the same physical spool two observation IDs.

Expected gross weight is remaining net weight plus tare. Depleted spools are excluded. Weight differences at exactly the tolerance count as candidates.

## Read the report

Candidate overlaps connect observations into independent groups. Within each group, the tool checks whether all observations can receive distinct candidate spool IDs. It then pins each candidate in turn and runs another bipartite matching check to see which options can occur in a complete assignment. The output includes local candidates and, where applicable, globally feasible candidates.

- `matched`: every complete assignment agrees; a spool ID is suggested.
- `ambiguous`: several complete assignments disagree.
- `no_match`: there is no local candidate within the tolerance.
- `contention`: a group has local candidates but not enough distinct spool IDs to explain all observations. Review every row in the group; no ID is suggested.

This model does not account for spool swaps, ink/adhesive weights, or unrecorded work. Check findings before relabeling, especially when the ledger contains unknown remnants. No logs, uploads, dependencies, or account access are required.

MIT license.
