module Coplan
  # The primary key is the SHA-256 of immutable, host-registered JavaScript.
  class ComponentBundle < ApplicationRecord
    def self.pin(entries)
      sources = entries.index_by { |entry| entry.fetch("sha256") }
      missing = sources.keys - where(id: sources.keys).pluck(:id)
      rows = missing.sort.map { |id| { id:, source: sources.fetch(id).fetch("source") } }
      insert_all(rows) if rows.any?
    end

    def self.ransackable_attributes(_auth_object = nil)
      %w[id]
    end

    def self.ransackable_associations(_auth_object = nil)
      []
    end
  end
end
