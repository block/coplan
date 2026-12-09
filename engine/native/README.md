# Coplan document processing

The native library uses Comrak 0.49.0, matching Commonmarker 2.6.3. Both source and precompiled companion gems require that exact Commonmarker version; Ruby-only installations retain the engine’s broader dependency range. It renders Markdown and builds a compact text index from the same parsed tree. Ruby still normalizes Coplan's Markdown extensions and sanitizes HTML.

The default backend remains Ruby. Enable comparison before enabling native responses:

```ruby
Coplan.configure do |config|
  config.document_backend = :verify       # :ruby, :verify, or :native
  config.prepare_document_writes = true   # reuse prepared replacement work
  config.document_write_backend = :verify # compare native replacement assembly
end
```

Read and write settings are independent. Returning them to `:ruby` and disabling preparation requires no data migration. Cached indexes are disposable; their keys include source, parser, engine version, extraction options, and rendering settings. They use the host's configured `Rails.cache`. A null cache stores nothing.

`verify` compares exact text, character positions, source spans, and operation metadata. Rendering comparison ignores only attribute order on `<pre>` and `<code>`, which Comrak randomizes. A mismatch raises an error. Unsupported raw-HTML source mapping uses the existing sanitizer and extractor and emits `fallback.documents.coplan`; unexpected errors are not silently ignored.

## Development

Ruby-only development needs no new tools. For native development, install Rust/Cargo and the C compiler required by your Ruby installation, then run:

```sh
bin/build-native
```

For a server that rebuilds and restarts when Rust files change, use `bin/dev-native -p 3107` with your isolated development `DATABASE_URL`. It enables native processing and only restarts the server it owns. An ordinary `bin/dev` remains Ruby-only unless configured otherwise.

When using `bin/build-native` directly, restart Rails after rebuilding. The command replaces the extension atomically so a running process keeps its original library safely. Ruby code still reloads normally; Rust code is not hot-swapped into a running process.

The native extension releases Ruby's GVL during parsing and replacement assembly. Positions are Unicode scalar offsets, matching Ruby string indexes. Browser UTF-16 conversion remains in the existing provenance and editing code.

## Tests

Use a dedicated test database:

```sh
COPLAN_NATIVE_REQUIRED=1 COPLAN_TEST_DOCUMENT_BACKEND=verify \
COPLAN_TEST_PREPARE_WRITES=1 RAILS_ENV=test \
DATABASE_URL=mysql2://root@localhost/coplan_document_pipeline_test \
bundle exec rspec --exclude-pattern 'spec/system/**/*_spec.rb'

DATABASE_URL=mysql2://root@localhost/coplan_document_pipeline_test \
bin/performance --backend native

cargo test --locked --manifest-path engine/native/Cargo.toml -p coplan-document-core
```

CI requires native loading; it cannot pass by skipping native coverage. The compatibility corpus includes all demo documents, generated Unicode inputs, and rendered fixtures captured from the reference commit recorded in `spec/fixtures/documents/rendering.json`. Those fixtures are evidence of the old behavior, not output to regenerate whenever a test fails.

The performance gate checks extraction and rendering allocations and scaling, exact source mappings, and sparse Unicode replacements. `--large` adds a multi-million-character extraction. Reports are written to `tmp/performance/`.

## Packaging

The optional `coplan-document-native` companion gem contains the extension. The engine gem does not include a locally built binary, and Ruby-only installations do not require Cargo.

```sh
# Source gem, built by the installing machine with Cargo:
cd engine/native
gem build coplan-document-native.gemspec

# Platform gem, built on the target platform:
bin/package-native
```

Run the second command from the repository root. Source gems support MRI 3.4 and 4.0. Each platform gem requires the Ruby minor version that built it; a Ruby 3.4 binary must not load into Ruby 4.0. CI tests source installation and platform installation on Linux and macOS using the repository's Ruby version. Package dependencies come from the frozen `engine/native/Gemfile.lock`. Platform artifacts are CI outputs, not published releases. Linux binaries must be built and checked against the deployment's minimum glibc version before distribution; a binary built on a newer Ubuntu runner is not a portable Linux release.

## Save behavior

Preparation uses an immutable saved version. The commit rechecks version and title dependencies, edit leases, and the human-edit fence. Changed dependencies use the existing conflict or rebase rules. Authorship, comment movement, and version creation remain in the transaction.

Direct replacement calls prepare before taking their lock. Browser saves still
hold the outer `SaveHumanDraft` lock during preparation, so this setting does not
yet reduce browser-save lock duration. Moving preparation outside that outer lock
requires retaining merge and dependency checks when the lock is acquired.

Diff selection and semantic edit resolution remain the Ruby reference algorithms, preserving their tie-breaking. Rust assembles disjoint replacements without repeatedly copying the entire document. Stale rebases remain on the reference path.

Reader-update delivery is a separate rollout step. This implementation does not add a queue, retry system, or new browser update protocol. The delivery design calls for delayed, grouped, best-effort updates whose failures cannot fail a save; those changes are not enabled by the native pipeline.

Selective section reuse, preserving component frames across browser updates, and browser/WASM processing are later rollout stages. They are not enabled by these settings.
