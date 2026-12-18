# Engine migrations are copied into the host app manually when bumping
# the coplan-engine gem version, via:
#
#   bin/rails coplan:install:migrations
#   bin/rails db:migrate
#
# We intentionally do NOT enhance db:migrate with install:migrations
# because deployed containers have a read-only filesystem.

namespace :coplan do
  desc "Install Coplan's required reference data (idempotent; see engine/db/seeds.rb)"
  task seed: :environment do
    Coplan::Engine.load_seed
  end

  namespace :demo do
    desc "Install the shared demo library (development/test only; preserves local edits)"
    task seed: :environment do
      require "coplan/development_seed"
      Coplan::DevelopmentSeed.call(performance: ENV["COPLAN_DEMO_PERFORMANCE"] == "1")
    end
  end
end

# db:prepare also migrates the host's separate queue database.
Rake::Task["db:prepare"].enhance do
  Coplan::Plan.reset_column_information
  Coplan::WritingProvenanceBackfillJob.start
end

Rake::Task["db:migrate"].enhance do
  Coplan::Plan.reset_column_information
  Coplan::WritingProvenanceBackfillJob.start
end
