# This migration comes from coplan (originally 20261222151500)
# MySQL stores virtual columns in the covering index and maintains them on
# provenance repairs. PostgreSQL would rewrite every version for stored fields.
class CoverCoplanAnalyticsEdits < ActiveRecord::Migration[8.1]
  TABLE = :coplan_plan_versions
  INDEX = "index_coplan_plan_versions_on_analytics_edits"
  KEY = %w[created_at revision analytics_actor_type analytics_named_agent api_token_id
    source_kind source_harness source_agent_name].freeze

  def up
    return unless mysql?

    # MySQL commits the column and index ALTERs separately. Resume after
    # either statement, including a failure to record the migration version.
    missing = definitions.except(*connection.columns(TABLE).map(&:name))
    alter_online(missing.map { |name, sql| "ADD COLUMN #{name} #{sql}" }) if missing.any?
    return if covering_index?

    alter_online([ "ADD INDEX #{INDEX} (#{KEY.join(', ')})" ])
  end

  def down
    return unless mysql?

    alter_online([ "DROP INDEX #{INDEX}" ]) if covering_index?
    names = definitions.keys & connection.columns(TABLE).map(&:name)
    alter_online(names.map { |name| "DROP COLUMN #{name}" }) if names.any?
  end

  private

  def mysql?
    connection.adapter_name.match?(/mysql|trilogy/i)
  end

  def covering_index?
    index = connection.indexes(TABLE).find { |candidate| candidate.name == INDEX }
    return false unless index
    raise "Unexpected index definition for #{INDEX}" unless index.columns == KEY
    true
  end

  def alter_online(clauses)
    execute "ALTER TABLE #{quote_table_name(TABLE)} #{clauses.join(', ')}, ALGORITHM=INPLACE, LOCK=NONE"
  end

  def definitions
    # Three full utf8mb4 names alone would exhaust InnoDB's 3072-byte key.
    # Keep the effective name for tool lookup and a separate flag for the
    # original name, which is evidence of an agent even on a "human" row.
    saved = source(:agent_name)
    {
      "analytics_actor_type" => "varchar(16) AS (LEFT(actor_type, 16)) VIRTUAL",
      "analytics_named_agent" => "boolean AS (REGEXP_LIKE(agent_name, '[^[:space:]]')) VIRTUAL",
      "source_kind" => projected_string(source(:kind), 16),
      "source_harness" => projected_string(source(:harness), 255),
      "source_agent_name" => projected_string("IF(REGEXP_LIKE(#{saved}, '[^[:space:]]'), #{saved}, agent_name)", 255)
    }
  end

  def source(field)
    "NULLIF(JSON_UNQUOTE(JSON_EXTRACT(writing_provenance, '$.write_source.#{field}')), 'null')"
  end

  def projected_string(expression, limit)
    "varchar(#{limit}) COLLATE utf8mb4_bin AS (LEFT(#{expression}, #{limit})) VIRTUAL"
  end
end
