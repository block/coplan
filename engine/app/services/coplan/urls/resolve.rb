module Coplan
  module Urls
    # Turns a browsable URL into the thing it points at.
    #
    #   /orders                            → library
    #   /orders/liveorder                  → folder
    #   /orders/liveorder/cart-roadmap     → plan
    #
    # Resolution walks one segment at a time — handle, then folder slug
    # within the previous folder, then a plan slug in whatever folder we
    # landed in. Nothing stores a joined path, which is why renaming a
    # folder can't invalidate anything below it.
    #
    # The last segment is ambiguous by nature: it might be a subfolder or
    # it might be a plan. Folders win. A folder has children hanging off
    # it, so mistaking a folder for a plan would break a whole subtree,
    # while the reverse breaks one document — and the plan can still be
    # reached with its disambiguating suffix.
    class Resolve
      # `redirect_to_path` is set when the request arrived at a stale but
      # recognizable path: the caller should 301 rather than render.
      Result = Struct.new(:library, :folder, :plan, :redirect_to_path, keyword_init: true) do
        def found? = library.present?

        # What the URL actually addressed, for the caller to authorize.
        def target = plan || folder || library
      end

      NOT_FOUND = Result.new.freeze

      def self.call(handle:, slug_path: nil)
        new(handle:, slug_path:).call
      end

      Walk = Struct.new(:address, :library, :segments, :folder_id)
      private_constant :Walk

      # .call's plan for many addresses at once, as
      # { [ library, slug_path ] => plan_id }, for callers that resolve every
      # link in a document. Costs one folder query per path depth and at most
      # two plan queries, however many addresses there are.
      #
      # Only addresses .call would answer with a plan directly are included.
      # Folders are left out. So are stale paths, which need the alias
      # table, and any lookup the database matched only loosely (MySQL
      # compares slugs case- and accent-insensitively): pass those to .call.
      def self.direct_plan_ids(addresses)
        walks = addresses.uniq.filter_map do |library, slug_path|
          segments = segments(slug_path)
          Walk.new([ library, slug_path ], library, segments, nil) if segments.any?
        end
        plan_walks = []
        depth = 0
        while walks.any?
          requested = walks.map { |walk| walk.segments[depth] }.uniq
          folders = Folder.where(
            library_id: walks.map { |walk| walk.library.id }.uniq,
            parent_id: walks.map(&:folder_id).uniq,
            slug: requested
          ).pluck(:library_id, :parent_id, :slug, :id).group_by { |library_id, parent_id, _, _| [ library_id, parent_id ] }

          walks = walks.filter_map do |walk|
            rows = folders.fetch([ walk.library.id, walk.folder_id ], [])
            next if rows.any? { |_, _, slug, _| !requested.include?(slug) }

            last = depth == walk.segments.length - 1
            if (folder = rows.find { |_, _, slug, _| slug == walk.segments[depth] })
              # Folders win, so a final segment naming one is not a plan.
              walk.folder_id = folder.last
              walk unless last
            elsif last
              plan_walks << walk
              nil
            end
          end
          depth += 1
        end

        requested = plan_walks.map { |walk| split_plan_segment(walk.segments.last) }
        slugs = requested.map(&:first).to_set
        candidates = direct_plan_candidates(plan_walks, slugs.to_a)
        plan_walks.zip(requested).each_with_object({}) do |(walk, (slug, suffix)), ids|
          rows = candidates.fetch(plan_parent(walk.library, walk.folder_id), [])
          next if rows.any? { |_, row_slug, _| !slugs.include?(row_slug) }

          # Suffixes compare case-insensitively in MySQL too: only a match
          # that is unique that way, and exact, is the one .call would find.
          matches = rows.select { |_, row_slug, row_suffix| row_slug == slug && row_suffix.to_s.casecmp?(suffix.to_s) }
          ids[walk.address] = matches.first.first if matches.one? && matches.first.last == suffix
        end
      end

      # { parent => [ [ id, slug, slug_suffix ] ] } for the plans filed in
      # the walked folders, or unfiled at the walked libraries' roots.
      def self.direct_plan_candidates(walks, slugs)
        candidates = {}
        filed, unfiled = walks.partition(&:folder_id)
        if filed.any?
          PlanPlacement.joins(:plan)
            .where(library_id: filed.map { |walk| walk.library.id }.uniq, folder_id: filed.map(&:folder_id).uniq, coplan_plans: { slug: slugs })
            .pluck(:library_id, :folder_id, "coplan_plans.id", "coplan_plans.slug", "coplan_plans.slug_suffix")
            .each { |library_id, folder_id, *plan| (candidates[[ :folder, library_id, folder_id ]] ||= []) << plan }
        end

        owner_ids = unfiled.map(&:library).select { |library| library.owner_type == "Coplan::User" }.map(&:owner_id).uniq
        if owner_ids.any?
          Plan.where(created_by_user_id: owner_ids, slug: slugs).where.not(id: PlanPlacement.select(:plan_id))
            .pluck(:created_by_user_id, :id, :slug, :slug_suffix)
            .each { |owner_id, *plan| (candidates[[ :unfiled, owner_id ]] ||= []) << plan }
        end
        candidates
      end
      private_class_method :direct_plan_candidates

      # Mirrors #find_plan's scopes; see Library#unfiled_plans.
      def self.plan_parent(library, folder_id)
        return [ :folder, library.id, folder_id ] if folder_id

        [ :unfiled, library.owner_id ] if library.owner_type == "Coplan::User"
      end
      private_class_method :plan_parent

      def self.segments(slug_path)
        slug_path.to_s.split("/").map { |segment| segment.strip.downcase }.reject(&:blank?)
      end

      # Plans are addressed by slug within the folder they're filed in
      # (or filed nowhere, at the library root). The optional `~suffix`
      # disambiguates two plans whose titles slugify the same way.
      def self.split_plan_segment(segment)
        # rpartition puts the whole string in its *last* slot when the
        # separator is absent, so the no-suffix case is split explicitly.
        return [ segment, nil ] unless segment.include?("~")

        head, _, tail = segment.rpartition("~")
        [ head, tail.presence ]
      end

      def initialize(handle:, slug_path: nil)
        @handle = handle.to_s
        @segments = self.class.segments(slug_path)
      end

      def call
        library = Library.find_by_handle(@handle)
        return resolve_stale_handle if library.nil?
        return Result.new(library: library) if @segments.empty?

        walk(library)
      end

      private

      # Descends as far as the folder tree goes, then asks whether the
      # leftover segment names a plan.
      def walk(library)
        folder = nil
        @segments.each_with_index do |segment, index|
          child = library.folders.find_by(parent_id: folder&.id, slug: segment)
          if child
            folder = child
            next
          end

          # Not a folder — only the final segment may be a plan.
          return resolve_stale_path(library) unless index == @segments.length - 1

          plan = find_plan(library, folder, segment)
          return plan ? Result.new(library:, folder:, plan:) : resolve_stale_path(library)
        end

        Result.new(library:, folder:)
      end

      def find_plan(library, folder, segment)
        slug, suffix = self.class.split_plan_segment(segment)

        scope = if folder
          Plan.where(id: library.placements.where(folder_id: folder.id).select(:plan_id))
        else
          # No folder segment: the plan sits at the library root, which
          # means it has no placement row to find it by.
          library.unfiled_plans
        end

        scope.find_by(slug: slug, slug_suffix: suffix)
      end

      # A path we can't walk might still be a path we used to know.
      def resolve_stale_path(library)
        alias_redirect(File.join(library.handle, *@segments)) || NOT_FOUND
      end

      def resolve_stale_handle
        alias_redirect(File.join(*[ @handle, *@segments ].compact_blank)) || NOT_FOUND
      end

      def alias_redirect(path)
        rewritten = UrlAlias.rewrite(path)
        return nil if rewritten.nil? || rewritten == path

        Result.new(library: Library.find_by_handle(rewritten.split("/").first),
          redirect_to_path: rewritten)
      end
    end
  end
end
