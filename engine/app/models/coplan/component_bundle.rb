module Coplan
  # The primary key is the SHA-256 of immutable, host-registered JavaScript.
  class ComponentBundle < ApplicationRecord
    def self.pin(entries)
      sources = entries.index_by { |entry| entry.fetch("sha256") }
      missing = sources.keys - where(id: sources.keys).pluck(:id)
      rows = missing.sort.map { |id| { id:, source: sources.fetch(id).fetch("source") } }
      insert_all(rows) if rows.any?
    end

    def self.sources_for(digests)
      sources = where(id: digests).pluck(:id, :source).to_h
      missing = digests - sources.keys
      # Under repeatable read, a concurrent insert can win the primary-key
      # race after this transaction took its snapshot. A locking read sees
      # the committed row even before this revision's transaction ends.
      if missing.any?
        sources.merge!(where(id: missing).order(:id).lock.pluck(:id, :source).to_h)
      end
      sources
    end

    def self.ransackable_attributes(_auth_object = nil)
      %w[id]
    end

    def self.ransackable_associations(_auth_object = nil)
      []
    end
  end
end
