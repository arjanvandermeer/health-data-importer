# Apple Health CSV backup

Issue: [#227](https://github.com/arjanvandermeer/health-data-importer/issues/227)

The iOS Settings screen exposes **Export Apple Health Data** only when the
Developer Tools master switch is enabled. Starting an export asks HealthKit for
read access, writes a protected temporary CSV, and opens the system save/share
sheet. Dismissing the sheet deletes the temporary export from the app container.

## Scope

HealthKit does not provide a “read everything” permission or an API that lists
every data type. The app therefore maintains an explicit catalog. It currently
covers regular quantity and category samples (body measurements, vitals,
activity, mobility, hearing exposure, nutrition, reproductive health, symptoms,
and self-care), workouts, and blood-pressure correlations. Types unavailable on
the installed iOS version are ignored safely.

This is not a replacement for the Health app's native **Export All Health Data**
archive. This version intentionally excludes:

- clinical/FHIR records, which require the Clinical Health Records capability,
  a separate usage description, a public privacy-policy URL, and dedicated FHIR
  handling;
- ECG, audiogram, heartbeat-series, workout-route, and attachment payloads,
  which need type-specific lossless encoders rather than a scalar CSV row;
- profile characteristics such as date of birth and biological sex, which are
  not HealthKit samples;
- activity summaries and newer structured records such as State of Mind, which
  also need dedicated non-sample or type-specific encoders;
- data the user declines to share. Apple does not reveal whether a read type was
  denied, so an empty result can also mean that no matching records exist.

Blood-pressure and food correlations are queried for backup purposes but are
deliberately excluded from the authorization request because HealthKit only
permits requesting their component quantity types. If access to a type is
denied or restricted, export continues with the accessible data.

## CSV and privacy behavior

- Rows use RFC 4180 quoting and UTC ISO-8601 timestamps.
- Quantity rows use a documented canonical unit; the original source, device,
  and metadata travel with each row.
- Metadata is sorted JSON encoded as Base64, preserving line breaks and commas
  without creating executable spreadsheet cells.
- Text cells beginning with spreadsheet formula prefixes are neutralized.
- Health values and metadata are never written to application logs or Sentry.
- The file uses complete file protection and is excluded from device backup.
- Large stores are queried and written in pages of 5,000 records.

To add another regular HealthKit type, extend `AppleHealthBackupCatalog` with its
identifier, display name, and canonical unit, then update the catalog inventory
test. Specialized record types need a dedicated encoder and compatibility test.
