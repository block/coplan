# Coplan document processing

Coplan requires Ruby 4+ and uses a Rust extension for Markdown parsing, source
indexes, and document replacements. The extension ships in `coplan-engine`.

Comrak 0.54.0 matches the pinned Commonmarker 2.10.0. Ruby still normalizes Coplan
extensions, sanitizes HTML, resolves semantic edits, and selects diffs. Raw HTML
and a few source constructs retain the existing Ruby mapping logic so comments
keep their exact character offsets. Those cases emit `fallback.documents.coplan`.
An unexpected parser error is never silently replaced with a Ruby result.

## Installation and production builds

Install Rust 1.100.0, a C toolchain, and libclang on the build machine. RubyGems
and Bundler compile the engine extension during installation, using `Cargo.lock`
with `--locked`. Both released gems and Git dependencies contain the Rust source.
The source gem excludes local binaries and Cargo build directories.

A Git engine bump rebuilds the extension for the new revision, even if the gem
version stays the same. Build on the target OS and architecture with the same
Ruby as production. Do not copy a development Mac binary into Linux. Cache keys
must include the engine lockfile/revision, Ruby ABI, OS, and architecture.

After installing the bundle, run:

```sh
bundle exec coplan-check-native
```

This checks loading, Unicode text, source positions, serialized indexes, and
replacement assembly without Rails or a database. Run it on cache hits too,
and again in the final runtime artifact. A missing or incompatible extension
must fail the build. Loading the engine also requires the extension, so a broken
installation fails at boot instead of silently using a slower implementation.
The runtime needs the compiled library, not Cargo, libclang, or source caches.

The example Dockerfile compiles in its build stage and checks the final image.
Hosts with a separate artifact builder must compile in that builder before their
Dockerfile packages the artifact. Keep deployment-specific tooling in the host.
To roll back, restore the previous complete artifact.

## Development

`bin/setup` builds the extension. `bin/dev` builds before starting Rails, watches
Rust files, and restarts its own server after a successful rebuild. Ruby code
reloads normally. Rust is never hot-swapped into a running Ruby process.

Bundler does not build local path dependencies. A host using a path override can
run `bundle exec coplan-build-native` before boot and after Rust changes, then
restart Rails. `bin/build-native` is the equivalent command in this repository.
The build uses a target directory for the current Ruby and platform and replaces
the library atomically; an existing process keeps its loaded library safely.

## Compatibility and performance

Run the RSpec suite with a dedicated test database. The compatibility
corpus compares text, every character position, source spans, HTML, and operation
metadata against the reference implementation. HTML comparison ignores only the
attribute order on `<pre>` and `<code>`, which Comrak randomizes. Historical
rendering fixtures must not be regenerated simply to make a failure pass.

```sh
DATABASE_URL=mysql2://root@localhost/coplan_document_pipeline_test bundle exec rspec
DATABASE_URL=mysql2://root@localhost/coplan_document_pipeline_test bin/performance
cargo test --locked --manifest-path engine/native/Cargo.toml -p coplan-document-core
ruby script/check-native-install
```

The installation test builds a source gem, installs it outside the checkout,
then tests two Git engine revisions with the same gem version. A changed native
marker must become visible after `bundle update coplan-engine`; a stale binary
fails the test. Linux and macOS CI run this check.

Benchmark scripts compare the Rust implementation with the reference. See
[performance checks](../../docs/PERFORMANCE.md) for budgets and request trials.

## Rolling out on a host

By default the engine loads its extension on first use. Set
`COPLAN_DOCUMENTS_RUBY_ONLY=1` and restart web and job processes to run
without loading the Coplan extension. Keep building and checking the binary
at installation time. Commonmarker itself also uses native code.

To try individual plans, set `config.document_processor` in `Coplan.configure`
to a callable taking a plan and `:read` or `:write`. Return `:native` to opt
in. The decision covers the reader, body fragments, API snapshots and
document saves for that request. With a policy installed, missing context,
policy errors and other return values select Ruby. Jobs without a plan scope
stay on Ruby. The process override takes precedence over the policy.

Select by stable plan ID so collaborators agree. Compare immutable inputs
outside the request. Never retry a write after a processor error.

## Save behavior

Preparation uses a saved version. The commit rechecks version and title,
leases, and the human-edit fence before using prepared results. Authorship,
comment movement, and immutable version creation remain transactional.
Browser saves still hold their outer draft lock during preparation; this change
does not eliminate all save latency. Diff tie-breaking and stale rebases retain
the existing algorithms. Rust releases the GVL while parsing and assembling
replacements. Its character offsets match Ruby Unicode scalar indexes; browser
UTF-16 conversion remains at the existing boundary.
