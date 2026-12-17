module Coplan
  module References
    class ExtractFromContent
      def self.call(plan:, content: nil)
        new(plan:, content:).call
      end

      def initialize(plan:, content: nil)
        @plan = plan
        @content = content
      end

      def call
        content = @content || @plan.current_content
        return remove_all_extracted if content.blank?

        found_urls = extract_urls(content)
        existing = Reference.where(plan_id: @plan.id).to_a
        # Once per distinct URL, not once per mention, and as one batch: a
        # document's links share the handle, folder and plan lookups, and
        # only a stale readable address walks the alias table on its own.
        #
        # No `own_host` — this runs from a model callback, with no request to
        # ask. A readable address is recognized here by resolving, which is
        # the stronger test anyway.
        links = Reference.resolve_links(found_urls.keys, excluding: @plan.id)

        return if changes_for(existing, found_urls, links).values.all?(&:empty?)

        attempts = 0
        begin
          # URL resolution can take time. Re-read ownership under row locks
          # before writing so a manual edit made meanwhile always wins.
          Reference.transaction(requires_new: true) do
            current = Reference.where(plan_id: @plan.id).order(:id).lock.to_a
            changes = changes_for(current, found_urls, links)
            Reference.where(id: changes[:removed]).delete_all if changes[:removed].any?
            Reference.where(id: changes[:released]).update_all(key: nil) if changes[:released].any?
            Reference.insert_all!(changes[:created]) if changes[:created].any?
            changes[:changed].each { |ref, attributes| ref.update_columns(attributes) }
          end
        rescue ActiveRecord::RecordNotUnique, ActiveRecord::Deadlocked => error
          # New rows cannot be locked before they exist. Roll back this batch
          # and rebuild from current rows after a competing insert wins.
          # MySQL deadlocks invalidate enclosing transactions too; their owner
          # must retry the whole transaction, not only this savepoint.
          raise if error.is_a?(ActiveRecord::Deadlocked) && Reference.connection.transaction_open?
          attempts += 1
          retry if attempts < 3
          raise
        end
      end

      private

      def changes_for(existing, found_urls, links)
        by_url = existing.index_by(&:url)
        extracted, explicit = existing.partition { |ref| ref.source == "extracted" }
        removed, kept = extracted.partition { |ref| !found_urls.key?(ref.url) }

        # Release changed keys before assigning new ones, so label swaps do not
        # collide with another reference's obsolete key. Explicit keys stay put.
        released, holding = kept.partition { |ref| ref.key && ref.key != found_urls.dig(ref.url, :key) }
        keys = (explicit + holding).filter_map { |ref| [ ref.key, ref.id ] if ref.key }.to_h

        now = Time.current
        created = []
        changed = {}
        found_urls.each do |url, meta|
          ref = by_url[url]
          # Don't overwrite explicit references
          next if ref&.source == "explicit"

          id = ref&.id || SecureRandom.uuid_v7
          key = meta[:key].presence
          key = nil if key && keys.fetch(key, id) != id
          keys[key] = id if key
          ref_type, target_plan_id = links.fetch(url)
          attributes = {
            key: key,
            title: meta[:title].presence&.truncate(Reference::EXTRACTED_TITLE_LIMIT, omission: "…") || ref&.title,
            reference_type: ref_type,
            source: "extracted",
            target_plan_id: target_plan_id
          }

          if ref.nil?
            # Lists order references by created_at with no tiebreak, so new
            # rows keep distinct timestamps in document order, as one save
            # per row gave them.
            created_at = now + Rational(created.size, 1_000_000)
            created << attributes.merge(id: id, plan_id: @plan.id, url: url, created_at: created_at, updated_at: created_at)
          elsif attributes.any? { |name, value| ref[name] != value }
            changed[ref] = attributes.merge(updated_at: now)
          end
        end

        { removed: removed.map(&:id), released: released.map(&:id), created: created, changed: changed }
      end

      def remove_all_extracted
        @plan.references.extracted.delete_all
      end

      def extract_urls(content)
        # Embedded URLs describe a content block, not a citation. In particular,
        # a quoted src must not create a bare-URL reference ending in a quote.
        content = ContentRegions::Split.component_mask(content).lines.reject { |line| ContentRegions::Iframe.call(line.chomp) }.join
        urls = {}  # url => { title:, key: }

        # Match markdown reference-style link definitions: [key]: url "optional title"
        seen_labels = Set.new
        content.scan(/^\[([^\]]+)\]:\s+(https?:\/\/\S+)(?:\s+"([^"]*)")?/m) do |key, url, title|
          next unless seen_labels.add?(key.squish.downcase(:fold))

          url = url.strip
          k = key.strip.downcase.gsub(/[^a-z0-9_-]/, "-").gsub(/-+/, "-").truncate(64, omission: "")
          k = nil unless k.match?(Reference::KEY_FORMAT)
          urls[url] ||= { title: title&.strip, key: k }
        end

        # Match markdown inline links: [title](url)
        content.scan(/\[([^\]]*)\]\(([^)]+)\)/) do |title, url|
          url = url.strip
          next unless url.match?(%r{\Ahttps?://})
          urls[url] ||= { title: title.strip, key: nil }
        end

        # Match bare URLs that aren't already inside markdown link syntax
        stripped = content.gsub(/\[([^\]]*)\]\(([^)]+)\)/, "").gsub(/^\[([^\]]+)\]:\s+\S+.*$/, "")
        stripped.scan(%r{https?://[^\s<>\]\)]+}) do |url|
          url = url.chomp(".").chomp(",").chomp(")").chomp(";")
          urls[url] ||= { title: nil, key: nil }
        end

        urls
      end
    end
  end
end
