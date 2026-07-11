# Cotabbist Personalization Diagnostics

Cotabbist keeps two deliberately separate diagnostic paths:

1. A rolling, content-free ledger for routine quality analysis.
2. Full prompt/response logging only when the app is launched with the existing
   `-cotabby-debug` argument.

The first path is suitable for normal use. The second can contain sensitive text and should only
be enabled for a short, controlled reproduction.

## Content-free ledger

Open **Settings > Personalization > Quality diagnostics** and choose **Export Diagnostics**. The
export is JSON with schema version 2 and at most 500 requests. It never includes typed text,
prompts, generated text, examples, clipboard contents, OCR text, URLs, window titles, or field
labels.

Each request is correlated by `id` across these stages:

- request creation and selected engine;
- actual backend and model, including Apple Intelligence fallback;
- prompt/context routing and retrieval quotas;
- generation latency, raw and normalized character counts, log probability, and stop reason;
- native n-gram match depth, adjusted-token count, and maximum applied scale;
- post-generation suppression, display/accept timestamps, accepted-character counts, and terminal reasons;
- fixed failure category when generation throws.

The ledger also records sampling settings and boolean presence flags for surface, window, domain,
field metadata, language, user profile, clipboard, and visual context. These fields reveal which
inputs influenced a request without preserving their content.

## Triage workflow

For a bad suggestion, first reproduce it several times with personalization off, then with the
intended strength. Export diagnostics after both runs and compare requests for the same app and
model.

1. Check `actualEngine`, `modelIdentifier`, and `fallbackReason`. A backend or model change is not a
   personalization regression.
2. Check `exampleCount` and its exact-context, same-app, and cross-app split. Zero examples points to
   collection, retention, context-key, or retrieval filtering rather than model sampling.
3. Check `profileEntryCount` and `personalizationDiagnostics`. A populated profile with zero matched
   tokens means the current token history had no learned n-gram edge. A high match depth and scale on
   a bad completion points to profile construction or excessive strength.
4. Check raw versus normalized character counts and `suppressionReason`. Raw output with zero
   normalized output means the completion normalizer or a display-time guard rejected generation.
5. Check `wasShown`, `wasAccepted`, and `acceptedCharacters`. Generated-but-not-shown requests are a
   presentation/staleness issue; shown-but-never-accepted requests are a relevance issue.
6. Compare latency and stop reasons. Truncation at the token limit or a large latency shift should be
   investigated independently from writing-style relevance.

For aggregate analysis, group by app, actual engine, model, personalization strength, and context
route. Useful rates are shown/generated, accepted/shown, average accepted characters per shown
request, suppression reason distribution, retrieval coverage, n-gram match coverage, and p50/p95
latency.

## Controlled prompt capture

If the ledger cannot explain a concrete failure, run a development build with `-cotabby-debug`,
reproduce only synthetic or non-sensitive text, and inspect the JSONL LLM I/O log. Delete that log
afterward. Full capture is intentionally not exposed as an always-on analytics setting because its
prompt includes the very content the normal ledger is designed never to retain.

## Reset boundaries

**Clear Diagnostics** removes only the content-free ledger. **Erase Personalization Data** removes
the encrypted writing database, SQLCipher sidecars, Keychain key, and diagnostics, and turns
learning off. Disabling the learning toggle pauses collection while preserving the encrypted corpus.
Importing Cotypist history does not modify the source database and can be repeated safely; existing
source IDs are updated rather than duplicated.
