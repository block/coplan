# GitHub CI

## Local checks in parallel

Run `bundle install`, install Node.js 22 with npm, and start MySQL. Then run:

```sh
bin/ci
```

This runs every RSpec file, including real-browser system specs, plus RuboCop,
translation linting, Impeccable, the gem and importmap audits, Brakeman, and
the demo seeds twice. It does not run `bin/setup`, alter the development
database, or replant your usual test database. Chrome for Testing is
provisioned by Selenium using the same local configuration as ordinary system specs.

Run `bin/impeccable-lint` to scan the Coplan engine stylesheets on their own.
The GitHub lint job uses the same command with `--github` to annotate affected
lines. Primary findings and scan errors fail lint. Advisories appear as notices.

[parallel_tests](https://github.com/grosser/parallel_tests) runs RSpec in separate
processes. The default is half the detected CPU count, capped at eight and at
least one. The non-browser pool runs first, followed by a browser pool capped at
four. These pools do not overlap. Rake runs the independent lint/security checks
concurrently in an earlier phase; RuboCop's nested parallelism is disabled.
To use more cores or less memory:

```sh
bin/ci --jobs 12 --browser-jobs 6
bin/ci --jobs 2 --browser-jobs 1
bin/ci --jobs 1
```

Each RSpec process and the seed check get a newly named database, unique to
this checkout and invocation, and a separate schema file. The gem assigns
`TEST_ENV_NUMBER` starting at 1; `CiDatabase` maps that number and the pool to
private database/schema names before Rails loads. The database account needs
permission to create and drop databases. Databases are dropped after each check,
including after failures and Ctrl+C. If the coordinator is forcibly killed or
the database server becomes unavailable, cleanup may need to be done manually;
the database names are in the check logs.

Without `DATABASE_URL`, workers use the test connection in `config/database.yml`.
With it, workers retain its connection settings and replace the database name.
For example, PostgreSQL checks migrate each new database instead of loading the
MySQL schema:

```sh
DATABASE_URL=postgresql://postgres@localhost/coplan_local_test bin/ci
```

Preview the worker limits and checks without running commands:

```sh
bin/ci --list
```

The gem balances files by recorded runtime when enough measurements exist,
falling back to file size. Browser and non-browser runtime logs live at
`tmp/parallel_runtime_browser.log` and `tmp/parallel_runtime_specs.log`.
Every discovered spec runs once. Rake prints each check's start, result and log
path. Pool logs, numbered RSpec JSON reports, private schema files, and
`summary.json` remain under the printed `tmp/local-ci/<run>/` directory.
An empty suite, a missing report, a failed audit, or a cleanup failure makes
`bin/ci` exit nonzero. Other checks finish so one failure does not hide their results.
Repeat a test order with `bin/ci --seed <printed-seed>`; keep the same worker
counts and runtime logs to preserve the same groups. GitHub's extra repeated
regression cohorts remain available separately through `bin/rspec-stress`.

## GitHub Actions

The workflow in `.github/workflows/ci.yml` runs these jobs independently:

| Job | Database | Runner | Coverage |
| --- | --- | --- | --- |
| Lint | None | `ubuntu-latest` | RuboCop, [translation catalogs](INTERNATIONALIZATION.md#check-a-change), and Impeccable CSS checks |
| MySQL non-browser | MySQL | `ubuntu-x86-runners` | Every spec outside `spec/system/` |
| PostgreSQL non-browser | PostgreSQL | `ubuntu-x86-runners` | Every spec outside `spec/system/`, migration replay, reference seed idempotency |
| MySQL browser (four shards) | MySQL | `ubuntu-x86-runners` | Every spec in `spec/system/`, exactly once |
| MySQL browser stress (five repetitions) | MySQL | `ubuntu-x86-runners` | All four regression groups with a different seed in each job |

Block's [open-source CI guide](https://dev-guides.sqprod.co/docs/develop/open-source/guides/continuous-integration#larger-runners)
documents the larger runner pool as 16 CPUs, 64 GB RAM, and 600 GB disk. Ask OSPO in
`#opensource` if the repository cannot access the group.

Each job has its own database and, where needed, browser. A matrix failure cancels the remaining
jobs in that matrix to save runner time. Completed and failed jobs preserve their
reports and screenshots; cancelled jobs do not upload artifacts. A new
push to a PR cancels its superseded run. Main builds run independently.

Browser sharding sorts the discovered spec paths and distributes them round-robin.
New files are included automatically. The randomized stress groups keep their
files together to exercise cross-file cleanup. Each of the original five seeds
still runs once for each group, on MySQL. The separate voice cleanup check also
runs once in its original defined order.

## Run locally

Browser specs share the synchronization setup described in
[Browser test synchronization](BROWSER_TESTS.md), including explicit manual mode
for tests that inspect unfinished requests or gestures.

Preview a browser shard without a database or Rails:

```sh
bin/rspec-system-shard 1 4 --list
```

Run that shard with the application's Ruby and bundle installed:

```sh
RAILS_ENV=test DATABASE_URL=mysql2://root@localhost/coplan_ci_local_test \
  bin/rails db:create db:schema:load
RAILS_ENV=test DATABASE_URL=mysql2://root@localhost/coplan_ci_local_test \
  bin/rspec-system-shard 1 4 --seed 123
```

Use a dedicated test database. Change the first number from 1 through 4 to try
each shard. Each invocation should run only its listed files and return nonzero
if any example fails.

Run the non-browser suite with either adapter's dedicated test database:

```sh
RAILS_ENV=test DATABASE_URL=mysql2://root@localhost/coplan_ci_local_test \
  bundle exec rspec --exclude-pattern 'spec/system/**/*_spec.rb' --seed 123
```

PostgreSQL CI creates its database with `db:create db:migrate`, sets
`SCHEMA=tmp/pg_schema.rb`, and invokes `coplan:seed` twice before running specs.
Use `?encoding=unicode` in its database URL to override the example host's
MySQL encoding. Actual runner availability and end-to-end timings must be checked
in GitHub Actions after publishing the workflow.
