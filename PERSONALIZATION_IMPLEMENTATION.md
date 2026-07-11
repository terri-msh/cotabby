# Cotabbist Personalization Implementation

This document records the implementation boundary between behavior recovered from Cotypist and
new code designed for Cotabbist. It is not a claim of source-level equivalence.

## Runtime flow

```text
Accessibility snapshot
  -> PersonalizationService
      -> SQLCipher user-input history
      -> context-routed example retrieval
      -> bounded profile corpus
  -> SuggestionRequestFactory
      -> CotypistCompletionPromptRenderer / FoundationModelPromptRenderer
  -> selected completion engine
      -> native n-gram logit adjustment for local llama
  -> normalizer and display guards
  -> content-free analytics outcome
```

Personalization is off by default. Enabling it starts local collection; disabling it pauses
collection and clears the live native profile. **Erase Personalization Data** deletes the database,
WAL/SHM sidecars, and the installation-specific Keychain key.

## Recovered behavior implemented directly

- Prompt inputs include global/per-app instructions, prefix, suffix, relevant previous writing,
  application and field facts, language, local date/time, optional clipboard, and optional OCR.
- Retrieval starts from 20 recent records, ignores examples shorter than 100 characters, selects
  one longest and one recent same-context/same-app record, optionally selects one recent cross-app
  record, and uses a 400-token example budget.
- The local lexical profile uses token context orders 1 through 5 and adjusts logits before the
  existing sampler chain.
- User-facing strength coefficients are `0`, `0.02`, `0.04`, `0.06`, and `0.08`.
- The application scale is:

  ```text
  gate = 1 / (exp(-steepness * ((top1 - top2) - branchThreshold)) + 1)
  depthMultiplier = 1 + depthGrowth * (matchedOrder - 1)
  scale = strength * gate * depthMultiplier
  ```

- Strong/maximum use branch threshold `3` and steepness `0.5`; lower levels use threshold `2` and
  steepness `1`. Maximum uses depth growth `0.75`; other levels use `0.5`.
- Only the deepest matching token context contributes to a sampling step.

## Intentional implementation choices

The recovered artifacts expose Cotypist's serialized token adjustments and application formula,
but not enough of its profile-training code to reproduce adjustment values exactly. Cotabbist
therefore builds them from repeated local continuations:

- n-grams never cross writing-record boundaries;
- a continuation must occur at least twice;
- its weight is positive log lift over the token's corpus-wide frequency;
- weights are capped at `8`, sorted deterministically, and limited to 16 branches per context;
- the corpus is limited to 1,000 recent records and 500,000 characters.

This builder is the main algorithmic approximation. It should be tuned from acceptance and
diagnostic evidence rather than described as a byte-for-byte Cotypist clone.

## Storage and privacy

- The `userInputs` table stores sanitized snapshots, context routing metadata, and whether a
  completion was accepted in that session.
- SQLCipher uses a random 32-byte key stored with
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
- Retention is 90 days with a hard limit of 10,000 rows.
- Secure fields, Cotabbist's own UI, URL credentials/query/fragment, and common credential shapes
  are excluded or redacted.
- Existing Cotypist history can be imported read-only from its SQLCipher database. Records are
  sanitized again, receive deterministic `cotypist:<source-id>` keys for idempotency, and are
  re-encrypted with Cotabbist's independent Keychain key. Screenshot blobs are never imported.
- Previous examples and the profile are built in memory; suggestion text is not stored as a
  separate training event. Accepted text naturally appears in the later field snapshot, while a
  rejected suggestion is replaced by what the user actually writes.

## Quality evidence

The rolling 500-request ledger is content-free and correlates selected versus actual engine,
fallback, model, settings, retrieval route, context-presence flags, generation and normalization,
native n-gram activity, suppression, display, acceptance, accepted-character count, and terminal
outcome. See [PERSONALIZATION_DIAGNOSTICS.md](PERSONALIZATION_DIAGNOSTICS.md).

## Validation still required

- Run the full Xcode test suite with a complete Xcode installation.
- Run the model-dependent inference test with `COTABBY_TEST_MODEL_PATH` set to each supported GGUF
  family.
- Compare personalization off/on using fixed prompts and sampler seeds, then run a real-use A/B
  period using acceptance and accepted-character rates.
- Inspect p50/p95 latency and main-thread pauses as the encrypted history approaches its row limit.
- Tune the approximate profile builder only after collecting enough matched-token and acceptance
  evidence to distinguish retrieval problems from excessive or ineffective logit bias.
