# TODO

- [ ] Refine the OpenRouter numeric privacy rule so it redacts standalone values without corrupting unit notation.
  - Evaluate this boundary-safe rule:
    `(?<![A-Za-z0-9_])[-+]?(?:\d+[.,]\d+|\d+|[.,]\d+)(?![A-Za-z0-9_])`
  - Verify it preserves `kg/m2`, `mL/min/1.73m2`, and `x10^9/L`.
  - Verify it still catches accidentally un-tokenized standalone values, ratios, percentages, and dates.
  - Once verified in production, remove the special `[REDACTED]`-to-`2` BMI unit repair.
  - Longer term, have the model identify stable source-row IDs and restore original values and units locally instead of asking the model to reproduce value tokens.
