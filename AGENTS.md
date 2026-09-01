# Agent quality contract

Before declaring a code change complete:

1. Add a regression test for every fixed defect.
2. Run `./scripts/quality-gate.sh`.
3. Do not weaken, delete, or skip a test merely to make a change pass.
4. Do not update expected fixtures without explaining the behavioral change.
5. Do not reduce coverage thresholds or mutation thresholds without explicit approval.
6. Preserve exact traceability from every extracted numeric value and unit to source text.
7. Report every skipped, unavailable, or non-deterministic check.
8. Never merge when a required check is failing.

Issues labeled `human action required` are not eligible for automated pickup.
Only a maintainer may clear that status after completing the recorded visual,
device, product-quality, or repeated-review decision.

Every handoff must state:

- tests added or changed;
- commands run and their results;
- coverage impact;
- live-model validation performed;
- remaining risks and skipped checks.
