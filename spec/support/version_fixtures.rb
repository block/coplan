# Test setup for legacy/empty bodies. Production model writes remain immutable.
module VersionFixtures
  def set_version_fixture(version, **attributes)
    if attributes.key?(:content_markdown)
      attributes[:content_sha256] = Digest::SHA256.hexdigest(attributes[:content_markdown].to_s)
    end
    Coplan::PlanVersion.where(id: version.id).update_all(attributes)
    version.reload
  end

  # Queries in the block that read stored version bodies for more than one
  # row. Lists must select metadata; single-version reads (LIMIT) are fine.
  def multi_row_version_body_reads
    reads = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      sql = payload[:sql].to_s
      next unless sql.match?(/\ASELECT\b.*\bFROM ["`]?coplan_plan_versions\b/m)
      next unless sql.match?(/coplan_plan_versions["`]?\.\*|\bcontent_markdown\b|\bdiff_unified\b|\boperations_json\b|\bwriting_provenance\b/)
      reads << sql unless sql.match?(/\bLIMIT\b/)
    end
    yield
    reads
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end
end

RSpec.configure { |config| config.include VersionFixtures }
