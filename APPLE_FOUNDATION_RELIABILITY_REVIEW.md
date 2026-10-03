# Apple Foundation Reliability Review

> Historical review/checkpoint evidence, not current setup instructions or release approval.
> See [current project status](Docs/PROJECT_STATUS.md) and the README for implemented behavior.
> Later work introduced shared source-candidate extraction, XLSX support, and user-owned models;
> statements below describe their original checkpoint and are preserved as evidence.

Date: 2026-08-01

## Sources Reviewed

- Apple Foundation Models overview: https://developer.apple.com/documentation/foundationmodels/
- `@Generable` structured output: https://developer.apple.com/documentation/foundationmodels/generable
- `LanguageModelSession` generation APIs: https://developer.apple.com/documentation/foundationmodels/languagemodelsession
- `GenerationOptions`: https://developer.apple.com/documentation/foundationmodels/generationoptions
- WWDC26 Foundation Models update: https://developer.apple.com/videos/play/wwdc2026/241/
- WWDC26 Machine Learning guide: https://developer.apple.com/wwdc26/guides/machine-learning/
- Foundation Models updates: https://developer.apple.com/documentation/Updates/FoundationModels
- Local SDK surface verified in Xcode's `FoundationModels.swiftinterface` for Xcode 26.2.

## Design Decision

Apple Foundation Models should keep the same extraction role as OpenRouter:

- full tokenized document in;
- model extracts patient, clinician, organization, encounter, and supported observations;
- model does not validate, normalize, reject, or map to HealthKit;
- Swift detokenizes and runs shared identity and HealthKit validation.

The Apple implementation should differ only where the provider API differs. OpenRouter uses HTTP chat completions plus JSON schema. Apple Foundation Models should use native guided generation with `@Generable` and `@Guide`, because that is Apple's current structured-output path.

## Code Review Findings And Implemented Improvements

1. Obsolete inline Apple provider

   Finding: `LLMClient.swift` contained an inline Apple provider that called `respond(to:)` and trusted raw model text. That path was obsolete once Apple needed model-specific reliability work.

   Implemented: Removed the inline provider and added `AppleFoundationModelProvider.swift` with Apple-only provider, prompt builder, availability helper, postprocessor, JSON encoder, and guided output types.

2. Apple output was not schema-guided

   Finding: The old Apple path asked for JSON text and depended on the model obeying prompt text. That is weaker than OpenRouter's strict schema and explains missing, null, or invented fields.

   Implemented: Added `AppleFoundationHealthExtraction` and related `@Generable` types with `@Guide` constraints for category, observation name, and list lengths. The Apple provider now calls `LanguageModelSession.respond(...generating:includeSchemaInPrompt:options:)`. Schema text is not embedded into the natural-language prompt, because live runs showed Apple exceeding the local model context window when prompt evidence plus schema text were both included.

3. Apple generation lacked deterministic options

   Finding: The Apple path did not set generation options. For extraction, variability is usually harmful after the document content has already been selected.

   Implemented: Apple now uses `GenerationOptions(sampling: .greedy, temperature: 0)`.

4. Apple availability failures were under-specified

   Finding: The previous error did not distinguish unsupported SDK/runtime from Apple Intelligence disabled, device ineligible, or model not ready.

   Implemented: Added `AppleFoundationAvailability` and expanded `LLMClientError` so Apple provider failures report the specific availability or generation detail.

5. Apple hallucinated rows could reach shared validation

   Finding: Earlier Apple runs emitted missing/null observations and invented patient metadata. Shared validation can reject those values, but the user-facing result becomes noisy and less trustworthy.

   Implemented: Added an Apple-only source-traceability postprocessor. It removes Apple observations unless `value` and `sourceText` are present and traceable to the tokenized source text and the source line semantically matches the observation name. It repairs Apple-rephrased `sourceText` from exact evidence lines, repairs missing units and status-word values such as "Afebrile" back to the quantitative token when the line proves the value, and repairs patient name/date-of-birth/sex from exact source labels. OpenRouter output is not affected.

6. Apple prompt still described raw JSON

   Finding: The Apple prompt contained raw JSON instructions and shape examples. That conflicts with guided Swift generation and duplicates the schema in prose.

   Implemented: Rewrote the Apple bundled prompt to describe extraction behavior, token handling, supported metrics, categories, and date formatting without asking the model to hand-write JSON.

7. iOS project source registration was incomplete

   Finding: The standalone Xcode project manually lists shared core Swift files. New core files must be added to the iOS project or simulator builds can diverge from SwiftPM builds.

   Implemented: Registered `AppleFoundationModelProvider.swift` in the iOS Xcode project source phase.

8. Regression coverage was missing for Apple cleanup behavior

   Finding: Existing tests covered provider selection and prompt selection, but not Apple-specific traceability cleanup or null-preserving encoding.

   Implemented: Added tests for untraceable Apple observations, untraceable patient metadata, Apple null-preserving JSON encoding, sourceText repair, unit repair, quantitative-value repair, semantic source matching, patient metadata repair, source-observation evidence hints, the supplemental backfill prompt, and the revised Apple prompt contract.

9. EnvLoader tests depended on ambient secrets

   Finding: `EnvLoader.loadLLMConfiguration` always read `ProcessInfo.processInfo.environment`, so tests could be affected by local OpenRouter proxy tokens. The scan also showed bundled `AppEnv.local` had higher file precedence than source-local `.env`, which is wrong for CLI and test overrides.

   Implemented: Added an injectable environment dictionary with the production default unchanged. The env-loader regression now passes an empty environment explicitly. Env-file precedence now treats bundled config as the lowest-priority fallback below source-local, current-directory, and home config files.

10. Apple recall needed explicit source evidence

   Finding: Live Apple runs were capable of accepting values after repair, but missed several supported observations already present in the document. The model was under-reading dense measurement lines.

   Implemented: Added an Apple-only source-observation evidence section to the Apple user prompt and a second, small Apple Foundation Models supplemental pass over those exact evidence lines. This is a recall hint/backfill only: the Apple model still performs the extraction, and the shared HealthKit validator still decides acceptance.

## Remaining Risks

- Apple model quality still needs live-device canaries. Offline tests can verify schema, traceability, and validation behavior, but not whether a specific OS/model build extracts every observation.
- The supported-observation list appears in prompt text, guided schema, and HealthKit mapping data. Tests cover important prompt drift, but a future refactor could centralize these constants more aggressively.
- Apple Foundation Models availability depends on runtime OS, device eligibility, Apple Intelligence state, language/locale, and local model readiness.
