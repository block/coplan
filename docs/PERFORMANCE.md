# Large document performance

Run `bin/performance` with a dedicated test database:

```sh
RAILS_ENV=test DATABASE_URL=mysql2://root@localhost/coplan_performance_test bin/rails db:create db:schema:load
DATABASE_URL=mysql2://root@localhost/coplan_performance_test bin/performance
```

The MySQL non-browser CI job runs this command on every pull request and main
push. A failure fails that job. Its test-report artifact includes
`tmp/performance/large-documents.json`, retained for 30 days. This command boots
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

The suite also builds and signs comment targets (`Plans::SourceTargets`) for
every cell of a table with 2,000 and 8,000 rows, ASCII and with one accented
character. It uses the same samples and the same scaling and Unicode CPU budgets
as extraction. Each case must produce a target per cell, and the target ranges,
labels and text must match between ASCII and Unicode. One accented character
once made each cell's character slice scan the document from the start: a
458 KB production plan with ~11k table cells spent over a second there. The
source target specs also guard against character-indexing a Unicode source.

## What the report does not guarantee

Uncached `render_plan_document` timings are recorded for ASCII and Unicode at
two sizes. They are explicitly diagnostic: the existing source-position CSS
selector has a separate scaling cost. Fix and establish a passing rendering
budget before making this a gate; do not increase thresholds to hide it.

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
