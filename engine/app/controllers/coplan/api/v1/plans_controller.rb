module Coplan
  module Api
    module V1
      class PlansController < BaseController
        include CommentSerialization

        before_action :set_plan, only: [ :show, :update, :version, :versions, :comments, :snapshot, :review_evidence, :locations, :writing_provenance ]
        before_action :authorize_plan_access!, only: [ :show, :update, :version, :versions, :comments, :snapshot, :review_evidence, :locations, :writing_provenance ]

        def index
          plans = Plan
            # Where each plan lives, preloaded whole. Two fields need it and
            # each needs more of it than it looks: `folder_path` walks the
            # folder's ancestors, and `url` walks those *and* the library for
            # its handle. Left to the associations that's several queries a
            # plan on a list endpoint agents page through.
            .includes(:plan_type, :created_by_user, :requested_by_user, :tags,
              placement: [ :library, { folder: { parent: { parent: { parent: :parent } } } } ])
            .visible_to(current_user)
            .order(updated_at: :desc)
          plans = apply_index_filters(plans)
          # folder_id filters by placement — any library's folder works
          # (folder ids are global), and the plans themselves stay
          # viewer-filtered above.
          if params[:folder_id].present?
            plans = plans.joins(:placement)
              .where(coplan_plan_placements: { folder_id: params[:folder_id] })
          end
          render json: plans.map { |p| plan_json(p) }
        end

        # Handing over the content is what earns a read receipt, which is
        # what lifts a Plans::HumanEditGuard block. Recorded here and in
        # #snapshot — the two endpoints that return current_content.
        def show
          record_plan_read!(@plan)
          render json: plan_json(@plan).merge(
            current_content: @plan.current_content,
            current_revision: @plan.current_revision,
            references: @plan.references.map { |r| reference_json(r) }
          )
        end

        def writing_provenance
          version = @plan.current_plan_version
          snapshot = version&.writing_provenance
          unless snapshot && snapshot["sha256"] == version.content_sha256
            WritingProvenanceJob.request(@plan)
            return render json: { status: "pending", revision: @plan.current_revision }, status: :accepted
          end
          data = { revision: version.revision, content_sha256: version.content_sha256, summary: snapshot.fetch("summary") }
          data.merge!(runs: snapshot.fetch("runs"), sources: snapshot.fetch("sources"), offset_unit: "unicode_codepoints") if params[:ranges] == "1"
          render json: data
        end

        def create
          if params[:plan_type].present?
            plan_type = resolve_plan_type_param
            return if performed? # resolve_plan_type_param rendered an error
          end

          if params[:content].nil?
            return render json: { error: "content is required" }, status: :unprocessable_content
          end

          # Plans are born published; `"visibility": "draft"` is the opt-in
          # for starting private.
          visibility = params[:visibility].presence || "published"
          unless Plan::VISIBILITIES.include?(visibility)
            return render json: { error: "visibility must be one of: #{Plan::VISIBILITIES.join(", ")}" }, status: :unprocessable_content
          end

          references = validated_references
          return if performed?

          requester = requester_params_for_create
          return if performed? # requester_params_for_create rendered an error

          plan = nil
          ActiveRecord::Base.transaction do
            plan = Plans::Create.call(
              **requester,
              title: nil,
              content: params[:content] || "",
              user: current_user,
              plan_type_id: plan_type&.id,
              visibility: visibility,
              actor_type: api_author_type,
              actor_id: api_user_id,
              agent_name: api_agent_name,
              api_token_id: api_token_id
            )

            # Filing happens in the same transaction as creation so a bad
            # folder param never leaves behind an unfiled plan (or, via
            # folder_path, orphaned folders) for a create that failed.
            if params.key?(:folder_id) || params.key?(:folder_path)
              folder = resolve_folder_params
              raise ActiveRecord::Rollback if performed? # resolve rendered an error
              if folder
                result = Plans::Place.call(plan: plan, folder: folder, actor: current_user, actor_type: api_author_type, agent_name: api_agent_name, api_token_id: api_token_id)
                unless result.success?
                  render json: { error: result.error }, status: :unprocessable_content
                  raise ActiveRecord::Rollback
                end
              end
            end

            # The plan's type contributes its default_tags; explicit tags in
            # the request are added on top. plan.plan_type (not the resolved
            # param) so the General fallback's defaults apply too.
            tags = plan.plan_type&.default_tags.to_a | Array(params[:tags]).map(&:to_s)
            plan.tag_names = tags if tags.any?

            references.each do |ref_params|
              next unless ref_params[:url].present?
              ref_type = ref_params[:reference_type].presence || Reference.classify_url(ref_params[:url], own_host: request.host)
              ref = plan.references.find_or_initialize_by(url: ref_params[:url])
              ref.assign_attributes(key: ref_params[:key], title: ref_params[:title], reference_type: ref_type, source: "explicit")
              ref.save!
            end
          end
          return if performed? # folder error rendered inside the transaction

          render json: plan_json(plan).merge(
            current_content: plan.current_content,
            current_revision: plan.current_revision
          ), status: :created
        rescue ActiveRecord::RecordInvalid => e
          render json: { error: e.message }, status: :unprocessable_content
        end

        def update
          policy = PlanPolicy.new(current_user, @plan)
          unless policy.update?
            return render json: { error: "Not authorized" }, status: :forbidden
          end

          permitted = {}
          visibility_updates = visibility_params_for_update
          return if performed? # visibility_params_for_update rendered an error
          permitted.merge!(visibility_updates)

          if params.key?(:plan_type)
            new_plan_type = resolve_plan_type_param
            return if performed? # resolve_plan_type_param rendered an error
            permitted[:plan_type] = new_plan_type
          end

          references = validated_references
          return if performed?

          # Snapshot before-state so LogEvent can record meaningful diffs.
          old_visibility = @plan.visibility
          old_archived = @plan.archived?
          old_tag_names = @plan.tag_names
          old_plan_type = @plan.plan_type
          tags_changed_by_retype = false

          # Folder resolution (which may create folders via folder_path in
          # the caller's library), the placement move, and the plan update
          # are one transaction: a request combining folder_path with an
          # invalid attribute must not leave behind orphaned folders or a
          # placement for an update that never happened.
          ActiveRecord::Base.transaction do
            if params.key?(:folder_id) || params.key?(:folder_path)
              folder = resolve_folder_params
              return if performed? # resolve_folder_params rendered an error
              result = Plans::Place.call(plan: @plan, folder: folder, actor: current_user,
                actor_type: api_author_type, agent_name: api_agent_name, api_token_id: api_token_id,
                record_alias: permitted.key?(:archived_at) ? permitted[:archived_at].nil? : nil)
              unless result.success?
                render json: { error: result.error }, status: :unprocessable_content
                raise ActiveRecord::Rollback
              end
            end

            @plan.lock!
            if params.key?(:tags) || params.key?(:plan_type)
              EditLease.enforce!(plan: @plan, lease_token: params[:lease_token])
            end
            @plan.tag_names = params[:tags] if params.key?(:tags)
            @plan.update!(permitted)

            # A retype adopts the new type's default_tags (union — existing
            # tags are never removed), mirroring what create does. After
            # update! so an invalid update never writes tags.
            if new_plan_type && new_plan_type != old_plan_type
              merged_tags = @plan.tag_names | new_plan_type.default_tags.to_a
              if merged_tags != @plan.tag_names
                @plan.tag_names = merged_tags
                tags_changed_by_retype = true
              end
            end
          end
          return if performed? # placement error rendered inside the transaction

          if new_plan_type && @plan.saved_change_to_plan_type_id?
            Plans::LogEvent.call(
              plan: @plan, actor: current_user, event_type: "plan_type_changed",
              before: old_plan_type&.name, after: new_plan_type.name,
              actor_type: api_author_type, actor_id: api_user_id, agent_name: api_agent_name, api_token_id: api_token_id
            )
          end

          if @plan.saved_changes?
            Broadcaster.replace_to(@plan, target: "plan-header", partial: "coplan/plans/header", locals: { plan: @plan })
          end

          if @plan.saved_change_to_plan_type_id?
            Broadcaster.replace_to(@plan, target: "plan-nav-context", partial: "coplan/plans/nav_context", locals: { plan: @plan })
          end

          if @plan.saved_change_to_visibility? && @plan.published? && old_visibility == "draft"
            Plans::LogEvent.call(
              plan: @plan, actor: current_user, event_type: "published",
              before: "draft", after: "published",
              actor_type: api_author_type, actor_id: api_user_id, agent_name: api_agent_name, api_token_id: api_token_id
            )
            Coplan::Analytics.track(
              "plan_published",
              user: current_user,
              plan_id: @plan.id,
              plan_type_id: @plan.plan_type_id,
              via: "api"
            )
          end

          if @plan.saved_change_to_archived_at? && @plan.archived? != old_archived
            Plans::LogEvent.call(
              plan: @plan, actor: current_user,
              event_type: @plan.archived? ? "archived" : "unarchived",
              actor_type: api_author_type, actor_id: api_user_id, agent_name: api_agent_name, api_token_id: api_token_id
            )
          end

          if params.key?(:tags) || tags_changed_by_retype
            new_tag_names = @plan.tag_names
            (new_tag_names - old_tag_names).each do |added|
              Plans::LogEvent.call(
                plan: @plan, actor: current_user, event_type: "tag_added", after: added,
                actor_type: api_author_type, actor_id: api_user_id, agent_name: api_agent_name, api_token_id: api_token_id
              )
            end
            (old_tag_names - new_tag_names).each do |removed|
              Plans::LogEvent.call(
                plan: @plan, actor: current_user, event_type: "tag_removed", before: removed,
                actor_type: api_author_type, actor_id: api_user_id, agent_name: api_agent_name, api_token_id: api_token_id
              )
            end
          end

          references.each do |ref_params|
            next unless ref_params[:url].present?
            ref_type = ref_params[:reference_type].presence || Reference.classify_url(ref_params[:url], own_host: request.host)
            ref = @plan.references.find_or_initialize_by(url: ref_params[:url])
            # Only emit a "reference_added" event for genuinely new references;
            # existing-reference updates fall through silently for now.
            was_new = ref.new_record?
            ref.assign_attributes(key: ref_params[:key], title: ref_params[:title], reference_type: ref_type, source: "explicit")
            ref.save!
            if was_new
              Plans::LogEvent.call(
                plan: @plan, actor: current_user, event_type: "reference_added",
                after: ref.url, metadata: { title: ref.title, reference_type: ref.reference_type },
                actor_type: api_author_type, actor_id: api_user_id, agent_name: api_agent_name, api_token_id: api_token_id
              )
            end
          end

          render json: plan_json(@plan).merge(
            current_content: @plan.current_content,
            current_revision: @plan.current_revision
          )
        rescue ActiveRecord::RecordInvalid => e
          render json: { error: e.record.errors.full_messages.join(", ") }, status: :unprocessable_content
        end

        def version
          version = @plan.plan_versions.find(params[:version_id])
          render json: version_json(version).merge(content_markdown: version.verified_content!, approval_scope: Reviews::Evidence::SCOPE)
        end

        def versions
          versions = @plan.plan_versions.order(revision: :desc)
          render json: versions.map { |v| version_json(v) }
        end

        # Where this plan is filed — "what folder is this document
        # actually in?". Now that a plan lives in exactly one place this
        # answers with at most one entry, but it stays an array: clients
        # already iterate it, and an unfiled plan legitimately has none.
        def locations
          placements = PlanPlacement.where(plan_id: @plan.id)
            .includes(:placed_by_user, library: :owner, folder: { parent: { parent: { parent: :parent } } })
          render json: placements.map { |placement|
            library = placement.library
            {
              library_id: library.id,
              library_name: library.name,
              owner: {
                type: library.owner_type.demodulize.underscore,
                id: library.owner_id,
                name: library.owner.respond_to?(:name) ? library.owner.name : nil,
                username: library.owner.respond_to?(:username) ? library.owner.username : nil
              },
              writable: library.writable_by?(current_user),
              folder_id: placement.folder_id,
              folder_path: placement.folder.path,
              folder_description: placement.folder.description,
              placed_by: placement.placed_by_user&.name,
              placed_at: placement.updated_at
            }
          }
        end

        def comments
          threads = @plan.comment_threads.includes({ comments: :reactions }, :created_by_user).order(created_at: :desc)
          render json: threads.map { |t| thread_json(t) }
        end

        def review_evidence
          render json: Reviews::Evidence.call(plan: @plan)
        end

        # Other people's drafts are readable by URL but omitted from the
        # index. Resolve their addresses with the reader's access policy,
        # including aliases for moved and renamed plans.
        def resolve
          plan = Urls::ResolvePlan.call(url: params[:url],
            bases: [ root_url, "#{request.base_url}#{root_path}" ])
          unless plan && PlanPolicy.new(current_user, plan).show?
            return render json: { error: "Plan not found" }, status: :not_found
          end

          render json: plan_json(plan)
        end

        def snapshot
          record_plan_read!(@plan)
          threads = @plan.comment_threads.includes({ comments: :reactions }, :created_by_user).order(created_at: :desc)
          references = @plan.references.order(created_at: :desc)
          collaborators = @plan.plan_collaborators.includes(:user)

          render json: plan_json(@plan).merge(
            current_content: @plan.current_content,
            current_revision: @plan.current_revision,
            comment_threads: snapshot_threads_json(threads),
            references: references.map { |r| reference_json(r) },
            collaborators: collaborators.map { |c| collaborator_json(c) },
            review_requests: @plan.review_requests.includes(:reviewer, :requested_plan_version, current_response: :plan_version, review_responses: :plan_version).map { |r| Reviews::Serialize.call(r) }
          )
        end

        private

        def validated_references
          references = params[:references]
          return [] if references.nil?

          unless references.is_a?(Array)
            return render json: { error: "references must be an array" }, status: :unprocessable_content
          end

          invalid_index = references.index { |entry| !entry.is_a?(ActionController::Parameters) }
          if invalid_index
            return render json: { error: "references[#{invalid_index}] must be an object" }, status: :unprocessable_content
          end

          references
        end

        # Index filtering. Canonical params: `visibility` (draft|published)
        # and `archived` (true opts archived plans in — they're excluded by
        # default). The legacy `status` param maps onto the same axes for
        # the deprecation window.
        def apply_index_filters(plans)
          if params[:archived].to_s == "true"
            plans = plans.archived
          elsif params[:status].present?
            plans = case params[:status]
            when "abandoned" then plans.archived
            when "brainstorm" then plans.active.where(visibility: "draft")
            else plans.active.where(visibility: "published")
            end
            return plans
          else
            plans = plans.active
          end
          plans = plans.where(visibility: params[:visibility]) if Plan::VISIBILITIES.include?(params[:visibility])
          plans
        end

        # Maps update params onto the canonical visibility/archival fields.
        # Accepts `visibility` + `archived` (canonical) and legacy `status`.
        # Publishing is one-way: an attempt to move a published plan back to
        # draft renders a 422 rather than silently unpublishing a document
        # people may have already read.
        def visibility_params_for_update
          updates = {}
          if params.key?(:status)
            unless Plan::LEGACY_STATUSES.include?(params[:status].to_s)
              render json: { error: "status is a legacy field; use visibility/archived. Legacy values: #{Plan::LEGACY_STATUSES.join(", ")}" }, status: :unprocessable_content
              return {}
            end
            updates.merge!(Plan.attributes_for_legacy_status(params[:status]))
          end
          if params.key?(:visibility)
            unless Plan::VISIBILITIES.include?(params[:visibility])
              render json: { error: "visibility must be one of: #{Plan::VISIBILITIES.join(", ")}" }, status: :unprocessable_content
              return {}
            end
            updates[:visibility] = params[:visibility]
          end
          if params.key?(:archived)
            updates[:archived_at] = params[:archived].to_s == "true" ? (@plan.archived_at || Time.current) : nil
          end

          if updates[:visibility] == "draft" && @plan.published?
            render json: { error: "Published plans cannot return to draft. Archive the plan instead." }, status: :unprocessable_content
            return {}
          end
          updates.delete(:visibility) if updates[:visibility] == @plan.visibility
          updates
        end

        # Resolves the `plan_type` param (a type name, case-insensitive) to a
        # PlanType. Every plan has a type, so a blank or unknown name is a
        # 422 listing the valid names — the error is the agent's discovery
        # path when it guesses. Renders and returns nil on bad input.
        def resolve_plan_type_param
          plan_type = PlanType.find_by_name(params[:plan_type]) if params[:plan_type].present?
          return plan_type if plan_type

          available = PlanType.order(:name).pluck(:name)
          message = if params[:plan_type].present?
            "Unknown plan_type \"#{params[:plan_type]}\"."
          else
            "plan_type cannot be blank — every plan has a type."
          end
          message += " Available types: #{available.map { |n| "\"#{n}\"" }.join(", ")}." if available.any?
          render json: { error: message }, status: :unprocessable_content
          nil
        end

        # Resolves `folder_id` / `folder_path` update params to a Folder (or
        # nil to unfile). `folder_path` finds-or-creates the hierarchy in the
        # caller's own library, which is what lets an agent organize a
        # library into folders that don't exist yet. Renders an error and
        # returns early on bad input.
        def resolve_folder_params
          if params[:folder_id].present?
            folder = Folder.find_by(id: params[:folder_id])
            render json: { error: "Unknown folder_id" }, status: :unprocessable_content unless folder
            folder
          elsif params[:folder_path].present?
            created = []
            folder = Folder.find_or_create_by_path!(
              params[:folder_path],
              library: current_user.library,
              created_by_user: current_user,
              created: created
            )
            created.each do |f|
              Libraries::LogEvent.call(
                library: current_user.library, actor: current_user, actor_type: api_author_type,
                agent_name: api_agent_name, api_token_id: api_token_id,
                event_type: "folder_created", folder: f, after: f.path
              )
            end
            folder
          else
            nil # blank folder_id / folder_path unfiles the plan
          end
        end

        def plan_json(plan)
          # Where the plan lives. Used to be viewer-relative — the caller's
          # own shelf — but a plan is filed in exactly one place now, so
          # every caller gets the same answer. The list endpoint preloads
          # this; single-plan responses take the one query.
          placement = plan.placement
          {
            id: plan.id,
            title: plan.title,
            # The document's address — the one a caller should hand to a
            # human. An agent that files a plan and then says where it went
            # has to be able to name it, and the id form isn't the name.
            url: plan_web_url(plan),
            visibility: plan.visibility,
            archived: plan.archived?,
            archived_at: plan.archived_at,
            # Legacy five-state field, kept for the deprecation window.
            status: plan.legacy_status,
            current_revision: plan.current_revision,
            writing_provenance: plan.writing_provenance_summary&.then { |summary| summary if summary["revision"] == plan.current_revision },
            tags: plan.tag_names,
            folder_id: placement&.folder_id,
            folder_path: placement&.folder&.path,
            plan_type_id: plan.plan_type_id,
            plan_type_name: plan.plan_type&.name,
            created_by: plan.created_by_user&.name,
            created_by_user: user_json(plan.created_by_user),
            requested_by_user: user_json(plan.requested_by_user),
            self_initiated: plan.self_initiated,
            created_at: plan.created_at,
            updated_at: plan.updated_at
          }
        end

        def version_json(version)
          {
            id: version.id,
            revision: version.revision,
            content_sha256: version.content_sha256,
            actor_type: version.actor_type,
            change_summary: version.change_summary,
            created_at: version.created_at
          }
        end

        def reference_json(ref)
          {
            id: ref.id,
            key: ref.key,
            url: ref.url,
            title: ref.title,
            reference_type: ref.reference_type,
            source: ref.source,
            target_plan_id: ref.target_plan_id
          }
        end

        def collaborator_json(collaborator)
          json = {
            id: collaborator.id,
            user: user_json(collaborator.user),
            role: collaborator.role
          }
          json[:approved_at] = collaborator.approved_at if collaborator.role == "approver"
          json[:highlighted_reason] = collaborator.highlighted_reason if collaborator.role == "highlighted"
          json
        end

        def snapshot_threads_json(threads)
          content = @plan.current_content
          stripped_data = if content.present?
            stripped, pos_map = Coplan::CommentThread.strip_markdown(content)
            { stripped: stripped, pos_map: pos_map }
          end

          threads.map do |t|
            occurrence = compute_anchor_occurrence(t, content, stripped_data)
            thread_json(t).merge(anchor_occurrence: occurrence)
          end
        end

        def compute_anchor_occurrence(thread, content, stripped_data)
          return nil unless thread.anchored?
          return nil if thread.anchor_kind.present?
          return 0 unless content.present? && thread.anchor_start.present? && stripped_data

          stripped = stripped_data[:stripped]
          pos_map = stripped_data[:pos_map]
          stripped_start = pos_map.index { |raw_idx| raw_idx >= thread.anchor_start }
          return nil if stripped_start.nil?

          normalized_anchor = thread.anchor_text.gsub("\t", " ")
          ranges = []
          start_pos = 0
          while (idx = stripped.index(normalized_anchor, start_pos))
            ranges << idx
            start_pos = idx + normalized_anchor.length
          end
          ranges.index { |s| s >= stripped_start } || 0
        end

        def thread_json(thread)
          {
            id: thread.id,
            status: thread.status,
            anchor_text: thread.anchor_text,
            anchor_kind: thread.anchor_kind,
            anchor_start: thread.anchor_start,
            anchor_end: thread.anchor_end,
            anchor_revision: thread.anchor_revision,
            anchor_context: thread.anchor_context_with_highlight,
            anchor_valid: thread.anchor_valid?,
            start_line: thread.start_line,
            end_line: thread.end_line,
            out_of_date: thread.out_of_date,
            created_by: thread.created_by_user&.name,
            created_by_user: user_json(thread.created_by_user),
            created_at: thread.created_at,
            comments: thread.comments.sort_by(&:created_at).map { |comment| comment_json(comment) }
          }
        end

        # Who a service account wrote the plan for: exactly one of
        # `requested_by` (a username) or `"self_initiated": true`. Only callers
        # the host allows (Configuration#plan_requester_allowed) may say,
        # because approval evidence excludes the requester from approvers.
        def requester_params_for_create
          return {} unless params.key?(:requested_by) || params.key?(:self_initiated)

          unless Coplan.configuration.plan_requester_allowed&.call(current_user)
            return render json: { error: "requested_by and self_initiated are only for service accounts" }, status: :forbidden
          end

          self_initiated = ActiveModel::Type::Boolean.new.cast(params[:self_initiated])
          if params.key?(:requested_by) == self_initiated.present?
            return render json: { error: "send either requested_by or \"self_initiated\": true" }, status: :unprocessable_content
          end
          return { self_initiated: true } if self_initiated

          requester = Coplan::User.find_by(username: params[:requested_by].to_s) if params[:requested_by].present?
          return { requested_by_user: requester } if requester

          render json: { error: "requested_by must be a Coplan username" }, status: :unprocessable_content
        end

        def user_json(user)
          return nil unless user
          {
            id: user.id,
            name: user.name
          }
        end
      end
    end
  end
end
