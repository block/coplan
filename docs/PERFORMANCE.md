# Large document performance

Run `bin/performance` with a dedicated test database:

```sh
RAILS_ENV=test DATABASE_URL=mysql2://root@localhost/coplan_performance_test bin/rails db:create db:schema:load
DATABASE_URL=mysql2://root@localhost/coplan_performance_test bin/performance
```

The MySQL non-browser CI job runs this command on every pull request and main
push. A failure fails that job. Its test-report artifact includes
`tmp/performance/large-documents-native.json`, retained for 30 days. This command boots
Rails but does not seed data, make requests or write application records.
Each workload is announced before it starts. Completed samples are saved
incrementally, so a timeout or later error leaves the measurements already
collected and the name of the interrupted workload in the report.

## What fails CI

The extractor runs on approximately 250,000 and 1,000,000 characters of plain
text, formatting, inline code, escapes and entities. Each size has an ASCII
variant and a variant with just one non-ASCII character. Sparse Unicode matters:
one accented character once made repeated Ruby character slices scan the whole
document, even when almost all text was ASCII.

After warming the parser, the suite alternates the four cases over three samples
and compares median process CPU time. Wall time and object allocations are also
recorded. CPU ratios reduce sensitivity to runner scheduling and machine speed;
they are not a production latency target.

The budgets are:

- Four times the input uses at most seven times the CPU and five times the
  object allocations. Linear work should be close to four times; quadratic work
  approaches sixteen times.
- One non-ASCII character costs at most three times the corresponding ASCII
  extraction.
- Extraction allocates at most twenty Ruby objects per source character. This
  catches large constant-factor allocation regressions that scaling alone misses.
- Normalized text, every anchor position and every source span match between
  ASCII and Unicode. The text must include every expected paragraph, with one
  position and span per character. Results must also be stable across samples.

The regular extractor specs guard against character-indexing a Unicode source
and cover CRLF, combining characters, emoji, entities, authored HTML, code and
footnotes. Keep these correctness checks alongside performance work. Matching
plain text alone does not prove comment anchors still work.

## What the report does not guarantee

Uncached `render_plan_document` timings are recorded for ASCII and Unicode at
two sizes. Rendering now has allocation and scaling gates too. These synthetic
budgets detect regressions; they do not establish a total request latency target.

Rendering allows at most 14 allocated objects per source character on Ruby 4.
On Ruby 4.0.10, the renderer and source-target code from `c9e5b6ca` measured
14.62–14.64 objects per character; the Rust shared DOM pipeline measured
13.35–13.37. The limit rejects the earlier renderer. Recalibrate against both
implementations when changing Ruby versions; do not raise the threshold simply
to match a failing run. Ruby versions before 4.0 are unsupported.

Table wrapping has a separate scaling check: 400 tables with surrounding Unicode
prose must use at most seven times the CPU of 100 tables. The output must preserve
every table and its visible text. This catches searching the entire document
again for each table.

Signed source targets are checked at 1,000 and 4,000 table rows with a leading
Unicode character. Four times the rows must use at most seven times the CPU;
cell text, character ranges, and signatures must remain exact. This catches
repeated character slicing across a long UTF-8 document.

History and the versions API list versions without their bodies; each
version's line counts are stored when it is saved. Request specs guard that
query shape. Versions saved before counts existed are counted once, on their
plan's first History view, and an imported revision without a stored diff
still diffs two full documents then. This extractor suite does not certify
History, SQL, concurrent requests, proxy queues or browser responsiveness.

Query counts are gated by specs instead, since this suite writes no records.
Reference extraction runs after every new version and once issued about five
queries per link, even when no link changed. Its spec now requires the same
query count for 5 and 200 references, and no writes when nothing changed.

For the multi-million-character case, run `bin/performance --large`. The report
includes Linux process peak RSS when available. It includes Rails boot, all
workloads and digest validation, so it is not a per-request memory limit.
On macOS, `/usr/bin/time -l bin/performance --large` also reports peak resident
memory. Allocated object counts do not measure object byte sizes: check peak
memory separately when adding document-sized maps, buffers or caches.

## Responding to a regression

Reproduce the failing case on the proposed change and its parent using the same
Ruby version and database configuration. Read all three measurements rather
than accepting one lucky rerun. Keep the report with the change. If a threshold
needs revision, explain the new workload or runtime behavior and retain a test
that rejects the original regression.

For each production performance incident, add a synthetic version of the
triggering document or workload and prove the new check fails before the fix.
Preserve text, anchor and span checks. Do not check in production documents.

After rollout, verify actual request percentiles, queue time, CPU and memory
headroom for large documents. Track page and snapshot requests separately from
intentional long-poll waits and SSE lifetimes. A local benchmark cannot establish
those production values.

## Request comparison

The shared performance demos and `bin/performance-requests` use the same
deterministic generator: approximately 100 KB, 1 MB, and 3 MB of multilingual
prose, tables, repeated phrases, and a large but inexpensive JavaScript component.

Run the full comparison serially, with no competing benchmark processes:

```sh
DATABASE_URL=mysql2://root@localhost/coplan_document_pipeline_test bin/performance-compare
```

This fails on any saved-text, operation-metadata, or checkpoint-position mismatch
and prints median request times. `--reports-only` rechecks the saved reports.
On macOS and Linux, `memory-*.txt` records each backend process's peak resident
memory, including boot and all document sizes. This is not per-request memory;
verification holds both implementations and should be evaluated separately.
The benchmark compares pure computations outside the engine gem. Run it
without a host rollout policy or emergency override. To measure one mode separately:

```sh
DATABASE_URL=mysql2://root@localhost/coplan_document_pipeline_test bin/performance-requests --backend ruby
DATABASE_URL=mysql2://root@localhost/coplan_document_pipeline_test bin/performance-requests --backend native
DATABASE_URL=mysql2://root@localhost/coplan_document_pipeline_test bin/performance-requests --backend verify
```

Use `--size 100kb` or `--samples 1` for a shorter trial. Build the native extension
first with `bin/build-native`. The script requires the test environment and an
explicit database URL. It creates its own user and documents and removes them
afterward; it does not reset the database or edit seeded examples.

Each sample changes a paragraph near the beginning, middle, or end, then runs
the human-save endpoint, authenticated API snapshot, and rendered-body endpoint.
Requests commit normally, including synchronous callbacks. Deferred jobs are
queued with the test adapter, without calling an AI provider. Measurements include
wall time, SQL time, preparation time, allocations, response size, and native
fallback count. Preparation includes SQL in some paths; do not add overlapping
timings together. Reports are saved incrementally in `tmp/performance/requests-*.json`.

Every save must persist the exact text and checksum, increment the revision, and
retain human authorship. Snapshots must return the exact content with valid
checkpoint ranges. Compare the reports' `checks` arrays between backends: saved
text digests, operation metadata digests, and anchor positions must match exactly.
The `verify` benchmark compares Rust processing with the Ruby reference;
its timings are not representative of native performance.

These are Rails integration requests with an uncached test configuration, not
browser or production latency measurements. They exclude network transfer,
browser rendering, and deferred jobs. Use the live demos to check typing, Saved,
reopening, History, and checkpoint discussions. Measure concurrent readers and
production memory separately before choosing a rollout capacity.

The browser-save path still holds its outer document lock during preparation.
Reader updates render after the outer transaction commits, so slow rendering
does not retain plan and foreign-key locks. A short transaction checks freshness
and publishes the rendered result in order, including for older open tabs.
Discussion locks never wait behind a child writer on MySQL or PostgreSQL.
If a discussion changes during rendering, publication re-renders it outside the
transaction, up to three attempts. The body and its discussion anchors travel in
one message. Continued contention skips that reader update; it does not fail the
save or change notification timing.
Delivery failures are reported without
failing a committed save. Rendering remains synchronous and still adds request
latency. Treat total save latency and concurrent editing as separate acceptance
criteria from snapshot speed.

## Browser save and backup checks

Run the browser regressions with a dedicated test database:

```sh
DATABASE_URL=mysql2://root@localhost/coplan_performance_test bundle exec rspec spec/system/editor_large_documents_spec.rb spec/system/editor_large_drafts_spec.rb spec/system/editor_recovery_spec.rb
```

The large-document test opens the shared 3 MB demo, edits its middle paragraph,
and compares the saved Markdown exactly, including Unicode and component source.
It records local open and save times in `tmp/large-document-browser.json`; those
times are diagnostic, not machine-independent latency budgets.

Draft backups include the document, its merge base, and authorship evidence.
Together these can exceed localStorage's quota even when the document is only
3 MB. New backups use IndexedDB; existing localStorage drafts remain recoverable.
Small drafts also keep a synchronous checkpoint until the IndexedDB write
commits. Navigation with an offline draft waits for a durable backup. Closing
the page attempts a final synchronous checkpoint and retains the unsaved-changes
prompt: a forced shutdown can still lose a large pending backup that exceeds
localStorage's quota. Do not describe queued writes as durable.

Retirement of saved or discarded backups survives a failed deletion, including
across tabs, and cleanup retries when storage recovers. Recovered copies are identified by digest so an
explicit discard preserves another tab's newer backup. Coalescing releases
superseded payloads as well as avoiding redundant writes. Retirement cancels
obsolete pending writes across save cycles; browser garbage-collection checks
bound retained snapshots while storage is stalled. Opening a legacy draft waits
for a durable backup of current edits and preserves them if that backup fails.
Discard suspends autosave and lifecycle backups, and retires older copies in
both storage backends.
New backups carry a per-writer sequence, so clock changes and equal timestamps
do not decide which copy can be deleted. Distinct legacy copies with unknown
ordering remain recoverable and require review when found together. Cleanup
retains retirement intent until both storage backends confirm deletion, and
never creates markers for unused slots.
The backup tests cover large payloads, legacy
recovery, ordered cleanup, newer draft preservation, pending writes at shutdown,
and storage failure alongside server saves and conflicts.

`spec/system/document_delivery_order_spec.rb` delivers revision updates out of
order and verifies that the header, document body, and signed discussion anchors
all retain the newer revision. It also delivers a delayed content header after
a visibility change and checks that sharing metadata remains current. Standard
replacement actions remain readable by tabs opened before deployment. These
checks protect rendering outside the write lock. Publication also checks child
comments, reactions, and provenance backfill so a slow render cannot overwrite
independently updated state. Higher content revisions take precedence over
header timestamps when application clocks move backwards.
