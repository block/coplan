module Coplan
  class PlansController < ApplicationController
    before_action :set_plan, only: [ :show, :content_body, :comments_body, :update, :publish, :hide, :archive, :unarchive, :move_to_folder, :toggle_checkbox, :update_content, :preview, :editor_lease, :editor_state, :writing_provenance ]
    # /plans/<uuid> is the legacy address; the readable one is canonical.
    # `only: [ :show ]` matters twice over — it's also why BrowseController,
    # which calls `show` as a method from its own action, doesn't bounce
    # the canonical URL straight back to itself.
    before_action :redirect_to_canonical_url, only: [ :show ]
    around_action only: [ :show, :content_body, :comments_body, :update_content, :toggle_checkbox, :preview ] do |controller, action|
      Documents.for_plan(@plan, controller.request.get? ? :read : :write, &action)
    end

    PER_PAGE = 20

    # "private" is the user-facing name; "draft" is the stored visibility
    # value and stays accepted so old links keep working.
    FILTERS = %w[published draft private archived].freeze
    UPDATED_WINDOWS = { "7d" => 7.days, "30d" => 30.days }.freeze

    # Sidebar workspace index — a Drive-style file browser. Two modes:
    #
    # - Level view (default): the current folder's contents — its direct
    #   subfolders (even empty ones) plus the plans filed directly in it.
    #   Root level shows root folders plus plans not filed anywhere.
    #   Breadcrumbs navigate up; clicking a folder goes down.
    # - Flat results: when ?filter=/?tag=/?plan_type=/?updated= narrows the
    #   view, one recency-sorted paginated list over the current folder's
    #   whole subtree (or everything, at root).
    #
    # Turbo-frame requests are page fetches for one of those lists and
    # render only the row page partial (`group` param: "level" pages the
    # direct-placement list, anything else the flat results).
    #
    # `@library` and `@folder` say which place is being browsed, and both
    # arrive from BrowseController, which resolved them from the path.
    # There is no folder param: a folder is a place, and places have
    # addresses — a folder that no longer exists no longer resolves, so
    # "that folder is gone" is a 404 on the way in rather than a check
    # here.
    def index
      @filter = FILTERS.include?(params[:filter]) ? params[:filter] : nil
      @filter = "draft" if @filter == "private"
      @updated_window = UPDATED_WINDOWS[params[:updated]] && params[:updated]
      load_folder_tree

      plans = library_plans.includes(:plan_type, :tags, :created_by_user, :current_version_stub)
      plans = apply_workspace_filters(plans)

      if filtered_view? || turbo_frame_request?
        plans = if params[:group] == "level" || (!filtered_view? && turbo_frame_request?)
          # Page fetch for the level view: direct placements only.
          placed_directly_in(plans, @folder)
        else
          in_folder_subtree(plans, @folder)
        end
        plans = filtered_plans(plans, @filter)
        plans = plans.order(updated_at: :desc, id: :desc)

        @page = [ params[:page].to_i, 1 ].max
        # to_a first: sizing the unloaded relation would issue an extra COUNT.
        page_rows = plans.limit(PER_PAGE + 1).offset((@page - 1) * PER_PAGE).to_a
        @has_next_page = page_rows.size > PER_PAGE
        @plans = page_rows.first(PER_PAGE)
        @plan_unread_counts = unread_counts_for(@plans)

        if turbo_frame_request?
          render partial: "coplan/plans/plan_page",
            locals: {
              plans: @plans,
              plan_unread_counts: @plan_unread_counts,
              page: @page,
              has_next_page: @has_next_page,
              group_key: params[:group].presence || "results",
              frame_filter: @filter,
              frame_folder: @folder&.id
            },
            layout: false
          return
        end
      else
        # Level view: this folder's subfolders + the plans filed right here.
        @subfolders = ((@folder ? @folder_children[@folder.id] : @root_folders) || [])
          .sort_by { |f| f.name.downcase }
        level = filtered_plans(placed_directly_in(plans, @folder), nil)
          .order(updated_at: :desc, id: :desc)
        page_rows = level.limit(PER_PAGE + 1).to_a
        @level_has_next_page = page_rows.size > PER_PAGE
        @level_plans = page_rows.first(PER_PAGE)
        @plan_unread_counts = unread_counts_for(@level_plans)
        load_recently_updated if @folder.nil?
      end

      @breadcrumbs = folder_ancestry(@folder)
      load_workspace_sidebar
      if @library == current_user.library
        no_store
        @favorite_plans = PlanFavorite.plans_for(current_user)
      end
      load_needs_attention
      @plan_types = PlanType.order(:name)
      @creation_plan_types = PlanType.creation_order(@plan_types)
      @show_onboarding_banner = Coplan.configuration.onboarding_banner.present? &&
        !current_user.created_plans.exists?
    end

    # Web endpoint behind the sidebar drag-and-drop and the row-menu
    # "Move to folder" fallback. Moves the plan into a folder of the
    # current user's library — it's a move, so it needs a claim on the
    # plan as well as the destination (Plans::Place enforces both sides).
    def move_to_folder
      folder = nil
      if params[:folder_id].present?
        folder = current_user.library.folders.find_by(id: params[:folder_id])
        unless folder
          respond_to do |format|
            format.json { render json: { error: I18n.t("coplan.common.messages.unknown_folder") }, status: :unprocessable_content }
            format.html { redirect_back fallback_location: helpers.own_library_browse_path(current_user), alert: I18n.t("coplan.documents.messages.unknown_folder") }
          end
          return
        end
      end

      result = Plans::Place.call(plan: @plan, folder: folder, actor: current_user)
      unless result.success?
        respond_to do |format|
          format.json { render json: { error: result.error }, status: :unprocessable_content }
          format.html { redirect_back fallback_location: helpers.own_library_browse_path(current_user), alert: result.error }
        end
        return
      end

      notice = folder ? I18n.t("coplan.common.messages.moved_name_to_level", name: @plan.title, level: folder.path) : I18n.t("coplan.documents.messages.removed_title_from_its_folder", title: @plan.title)
      respond_to do |format|
        format.json do
          render json: {
            folder_id: result.placement&.folder_id,
            folder_path: result.placement&.folder&.path,
            message: notice
          }
        end
        format.html { redirect_back fallback_location: helpers.own_library_browse_path(current_user), notice: notice }
      end
    end

    def show
      authorize!(@plan, :show?)
      # Old ?tab=history links: history is its own page now (the other
      # former tabs are same-page sections).
      return redirect_to helpers.plan_history_browse_path(@plan) if params[:tab] == "history"
      # Where the plan lives. One placement, the same for every reader —
      # it drives the compact jump up to the containing folder.
      @placement = PlanPlacement.includes(:library, folder: { parent: { parent: { parent: :parent } } })
        .find_by(plan_id: @plan.id)
      @my_folders = current_user.library.folders.order(:name).to_a
      @threads = @plan.comment_threads.with_kept_comments.includes({ comments: [ :agent_harness, { reactions: :user } ] }, :created_by_user).order(:created_at)
      # The reader view joins auto-extracted resources to their Markdown
      # citations by URL, then lists the remaining resources in the same
      # References section.
      @references = @plan.references.order(reference_type: :asc, created_at: :desc)
      @attachments = @plan.attachments_attachments.includes(:blob).order(created_at: :desc)
      @draft_content = @plan.current_content.to_s
      @base_revision = @plan.current_revision
      # Order matters: compute the one-time "changed since you last looked"
      # highlights against the old last_seen_at, then advance it — so the
      # next visit renders clean.
      @changed_sections = changed_sections_since_last_visit
      @favorited = current_user.plan_favorites.exists?(plan: @plan)
      @prefetched = prefetch_request?
      unless @prefetched
        record_visit
        PlanFavorite.record_view(plan: @plan, user: current_user) if @favorited
      end
    end

    def content_body
      authorize!(@plan, :show?)
      response.headers["Cache-Control"] = "no-store"
      response.headers["X-Coplan-Revision"] = @plan.current_revision.to_s
      render partial: "coplan/plans/content_body", locals: { plan: @plan }, layout: false
    end

    def comments_body
      authorize!(@plan, :show?)
      response.headers["Cache-Control"] = "no-store"
      @threads = @plan.comment_threads.with_kept_comments.includes({ comments: [ :agent_harness, { reactions: :user } ] }, :created_by_user).order(:created_at)
      render partial: "coplan/plans/thread_collection", locals: { plan: @plan, threads: @threads }, layout: false
    end

    # A full page (reached from the header's clock icon), not a tab —
    # Backspace or the back link returns to the document. Lives at
    # <document>/history; the actions below are the pages under it.
    def history
      authorize!(@plan, :show?)
      load_version(revision: params[:to].presence || @plan.current_revision)
      @history_items = @plan.history_items
    end

    # One past version, addressed by the revision number the history list
    # shows — <document>/history/7.
    def version
      authorize!(@plan, :show?)
      load_version
    end

    # The same comparison as a bare fragment, for the turbo-frame that the
    # history page loads it into (rendered without a layout — see
    # BrowseController::PAGES).
    def version_diff
      authorize!(@plan, :show?)
      load_version
    end

    def update
      authorize!(@plan, :update?)
      # expect (Rails 8) turns a malformed payload into a 400, not a 500.
      plan_params = params.expect(plan: [ :title, :tag_names ])
      @plan.with_lock do
        EditLease.enforce!(plan: @plan, lease_token: params[:lease_token])
        apply_metadata_changes!(
          tag_names: plan_params.key?(:tag_names) ? plan_params[:tag_names] : nil
        )
      end
      broadcast_plan_update(@plan)
      redirect_to helpers.plan_browse_path(@plan), notice: I18n.t("coplan.documents.messages.plan_updated")
    end

    def new
      response.headers["Cache-Control"] = "no-store"
      response.headers["X-CSRF-Token"] = form_authenticity_token
      @new_plan_type = PlanType.find_by(id: params[:plan_type_id]) if params[:plan_type_id].present?
      return head :not_found if params[:plan_type_id].present? && !@new_plan_type
      @new_folder = current_user.library.folders.find_by(id: params[:folder_id]) if params[:folder_id].present?
      return head :not_found if params[:folder_id].present? && !@new_folder

      @plan = Plan.new(title: "", created_by_user: current_user, plan_type: @new_plan_type)
      @draft_content = MarkdownDocumentTitle.normalize(@new_plan_type&.template_content.to_s, fallback: "Untitled")
      @base_revision = 0
      load_tag_suggestions
      render :new_inline
    end

    def create
      plan_type = PlanType.find_by(id: params[:plan_type_id]) if params[:plan_type_id].present?
      return render json: { error: I18n.t("coplan.documents.messages.choose_a_valid_plan_type") }, status: :unprocessable_content if params[:plan_type_id].present? && !plan_type
      folder = current_user.library.folders.find_by(id: params[:folder_id]) if params[:folder_id].present?
      return render json: { error: I18n.t("coplan.common.messages.that_folder_no_longer_exists") }, status: :unprocessable_content if params[:folder_id].present? && !folder

      plan = Plans::CreateHumanDraft.call(user: current_user, title: params.dig(:plan, :title), content: params[:content],
        tags: params.dig(:plan, :tag_names), creation_key: params[:creation_key], plan_type: plan_type, folder: folder,
        input_sources: params[:input_sources].is_a?(ActionController::Parameters) ? params[:input_sources].to_unsafe_h : nil)
      @plan = plan
      edit_url = helpers.plan_browse_path(plan, edit: "continue")
      render json: editor_snapshot.merge(edit_url: edit_url, inline_after_create: true, id: plan.id,
        subscription_html: helpers.coplan_plan_streams(plan),
        update_url: update_content_plan_path(plan), state_url: editor_state_plan_path(plan), lease_url: editor_lease_plan_path(plan),
        attachments_url: plan_attachments_path(plan))
    rescue Plans::CreateHumanDraft::InvalidKey => error
      render json: { error: error.message }, status: :unprocessable_content
    rescue Plans::CreateHumanDraft::PlacementFailed => error
      render json: { error: error.message }, status: :unprocessable_content
    rescue ActiveRecord::RecordInvalid => error
      render json: { error: error.record.errors.full_messages.to_sentence }, status: :unprocessable_content
    end

    def editor_state
      authorize!(@plan, :edit_content?)
      response.headers["Cache-Control"] = "no-store"
      response.headers["X-CSRF-Token"] = form_authenticity_token
      render json: editor_snapshot
    end

    def writing_provenance
      authorize!(@plan, :show?)
      response.headers["Cache-Control"] = "no-store"
      version = @plan.current_plan_version
      snapshot = version&.writing_provenance
      unless snapshot && snapshot["sha256"] == version.content_sha256
        WritingProvenanceJob.request(@plan)
        return render json: { status: "pending", revision: @plan.current_revision }, status: :accepted
      end
      if request.format.json?
        render json: { revision: version.revision, summary: snapshot.fetch("summary"), rendered: Plans::WritingProvenance.rendered_sources(version) }
      else
        render partial: "coplan/plans/writing_provenance_details", locals: { summary: snapshot.fetch("summary") }
      end
    rescue Plans::WritingProvenance::InspectionLimit => error
      render json: { error: error.message }, status: :unprocessable_content
    end

    # Compatibility for already-open prototype tabs. Editing no longer acquires
    # a browser-session lease. Revision checks still protect their saves.
    def editor_lease
      authorize!(@plan, :edit_content?)
      @plan.with_lock do
        @plan.edit_lease&.destroy! if @plan.edit_lease&.holder_type == "human"
      end
      render json: { revision: @plan.current_revision }
    end

    def preview_draft
      render html: helpers.render_content_regions(params[:content].to_s, interactive: false), layout: false
    end

    # Human whole-document editing goes through the same pipeline as agent
    # edits: Plans::ReplaceContent diffs against the base revision, creates
    # an immutable PlanVersion with actor_type "human", preserves comment
    # anchors in unchanged regions, and broadcasts the new body. Optimistic
    # concurrency: disjoint edits merge; overlaps return both the current
    # server snapshot and a conflict, leaving the local draft intact.
    def update_content
      authorize!(@plan, :edit_content?)

      fields = params[:plan].present? ? params.expect(plan: [ :title, :tag_names ]) : {}
      metadata = fields.to_h.symbolize_keys.except(:title)
      baseline = params[:base_metadata].present? ? params.expect(base_metadata: [ :title, :tag_names ]).to_h.symbolize_keys : {}
      changed = false
      result = Plans::SaveHumanDraft.call(plan: @plan, content: params[:content].to_s.delete("\r"),
        base_revision: params[:base_revision].to_i, actor: current_user,
        metadata: metadata, base_metadata: baseline, finalize: params[:finalize] == true, overwrite_revision: params[:overwrite_revision],
        change_summary: params[:change_summary],
        input_sources: params[:input_sources].is_a?(ActionController::Parameters) ? params[:input_sources].to_unsafe_h : nil) do |updates|
        changed = apply_metadata_changes!(tag_names: updates[:tag_names])
      end
      broadcast_plan_update(@plan) if changed
      if request.format.json?
        render json: editor_snapshot.merge(no_op: result[:no_op] && !changed)
      else
        redirect_to helpers.plan_browse_path(@plan), notice: result[:no_op] && !changed ? I18n.t("coplan.documents.messages.no_changes_to_save") : I18n.t("coplan.documents.messages.plan_updated")
      end
    rescue Plans::MergeText::Conflict, Plans::ReplaceContent::StaleRevisionError => error
      @plan.reload
      if request.format.json?
        render json: editor_snapshot.merge(error: error.message, code: "overlapping_edits"), status: :conflict
      else
        @draft_content = params[:content].to_s
        @base_revision = params[:base_revision].to_i
        @conflict_revision = @plan.current_revision
        @conflict = true
        load_tag_suggestions
        render :edit_content, status: :conflict
      end
    rescue ActiveRecord::RecordInvalid => error
      render json: { error: error.record.errors.full_messages.to_sentence }, status: :unprocessable_content
    end

    # Renders submitted markdown for the editor's preview pane. Non-interactive
    # render: no checkbox wiring, since the content isn't saved yet.
    def preview
      authorize!(@plan, :show?)
      html = helpers.render_content_regions(params[:content].to_s, interactive: false)
      render html: html, layout: false
    end

    # One direction of the header visibility toggle: share a private plan
    # with the whole org. The other direction is #hide — visibility is a
    # two-way switch (archive is the tool for "done with this").
    def publish
      authorize!(@plan, :publish?)
      @plan.update!(visibility: "published")
      broadcast_plan_update(@plan)
      Plans::LogEvent.call(
        plan: @plan,
        actor: current_user,
        event_type: "published",
        before: "draft",
        after: "published"
      )
      Coplan::Analytics.track(
        "plan_published",
        user: current_user,
        plan_id: @plan.id,
        plan_type_id: @plan.plan_type_id,
        via: "web"
      )
      respond_to do |format|
        # The toggle fetches this: the header re-render carries the new
        # state flag, so the page repaints even when the ActionCable
        # broadcast can't reach this browser.
        format.turbo_stream { render turbo_stream: visibility_streams(I18n.t("coplan.documents.messages.shared_with_everyone_in_the")) }
        format.json { render json: { visibility: @plan.visibility } }
        format.html { redirect_to helpers.plan_browse_path(@plan), notice: I18n.t("coplan.documents.messages.plan_published_everyone_can_see") }
      end
    end

    # The other direction of the header eye: take a shared plan back to
    # Private. The URL keeps working (drafts are unlisted, not locked) —
    # this only withdraws the plan from discovery.
    def hide
      authorize!(@plan, :hide?)
      @plan.update!(visibility: "draft")
      broadcast_plan_update(@plan)
      Plans::LogEvent.call(
        plan: @plan,
        actor: current_user,
        event_type: "hidden",
        before: "published",
        after: "draft"
      )
      Coplan::Analytics.track(
        "plan_hidden",
        user: current_user,
        plan_id: @plan.id,
        plan_type_id: @plan.plan_type_id,
        via: "web"
      )
      respond_to do |format|
        format.turbo_stream { render turbo_stream: visibility_streams(I18n.t("coplan.documents.messages.private_again_hidden_from_lists")) }
        format.json { render json: { visibility: @plan.visibility } }
        format.html { redirect_to helpers.plan_browse_path(@plan), notice: I18n.t("coplan.documents.messages.plan_is_private_again_hidden") }
      end
    end

    # An archived plan leaves its current listing, so return to the folder
    # that contained it (or the library root when it was unfiled).
    def archive
      authorize!(@plan, :archive?)
      @plan.update!(archived_at: Time.current)
      broadcast_plan_update(@plan)
      Plans::LogEvent.call(plan: @plan, actor: current_user, event_type: "archived")
      destination = @plan.folder || @plan.library
      flash[:archive_undo_plan_id] = @plan.id
      flash[:archive_undo_plan_title] = @plan.title
      redirect_to helpers.browse_path_for(destination), status: :see_other
    end

    def unarchive
      authorize!(@plan, :unarchive?)
      @plan.update!(archived_at: nil)
      broadcast_plan_update(@plan)
      Plans::LogEvent.call(plan: @plan, actor: current_user, event_type: "unarchived")
      if params[:return_to_home].present?
        destination = @plan.folder || @plan.library
        respond_to do |format|
          format.turbo_stream { render turbo_stream: restore_workspace_streams }
          format.html { redirect_to helpers.browse_path_for(destination), status: :see_other, notice: I18n.t("coplan.documents.messages.plan_restored") }
        end
        return
      end
      respond_to do |format|
        format.turbo_stream { render turbo_stream: restore_streams(I18n.t("coplan.documents.messages.plan_restored")) }
        format.html { redirect_to helpers.plan_browse_path(@plan), notice: I18n.t("coplan.documents.messages.plan_restored") }
      end
    end

    def toggle_checkbox
      authorize!(@plan, :show?)

      old_text = params[:old_text]
      new_text = params[:new_text]
      base_revision = params[:base_revision]&.to_i

      unless old_text.present? && new_text.present? && base_revision.present?
        render json: { error: "old_text, new_text, and base_revision are required" }, status: :unprocessable_content
        return
      end

      checkbox_pattern = MarkdownHelper::TASK_LINE_PATTERN
      unless old_text.match?(checkbox_pattern) && new_text.match?(checkbox_pattern)
        render json: { error: "old_text and new_text must be task list items" }, status: :unprocessable_content
        return
      end

      # Optional 1-based source line carried by the rendered checkbox
      # (data-line); the service verifies line and text agree.
      line = nil
      if params[:line].present?
        line = Integer(params[:line], exception: false)
        if line.nil? || line < 1
          render json: { error: "line must be a positive integer" }, status: :unprocessable_content
          return
        end
      end

      Plans::ToggleCheckbox.call(
        plan: @plan,
        old_text: old_text,
        new_text: new_text,
        base_revision: base_revision,
        actor_id: current_user.id,
        line: line
      )

      render json: { revision: @plan.current_revision }
    rescue Plans::ReplaceContent::StaleRevisionError => e
      render json: { error: I18n.t("coplan.documents.messages.conflict"), current_revision: e.current_revision }, status: :conflict
    rescue Plans::ToggleCheckbox::LineMismatchError => e
      render json: { error: e.message, current_revision: e.current_revision }, status: :unprocessable_content
    rescue Plans::OperationError => e
      render json: { error: e.message }, status: :unprocessable_content
    end

    private

    def editor_snapshot
      { revision: @plan.current_revision, content: @plan.current_content.to_s,
        title: @plan.title, tags: @plan.tag_names.join(", "), url: helpers.plan_browse_path(@plan) }
    end

    # Tag updates with their audit events — shared by the metadata
    # PATCH (#update) and the unified editor (#update_content). Returns
    # true when anything actually changed.
    def apply_metadata_changes!(tag_names:)
      old_tag_names = @plan.tag_names

      @plan.tag_names = tag_names.to_s.split(",") unless tag_names.nil?

      changed = false
      new_tag_names = @plan.tag_names
      (new_tag_names - old_tag_names).each do |added|
        changed = true
        Plans::LogEvent.call(plan: @plan, actor: current_user, event_type: "tag_added", after: added)
      end
      (old_tag_names - new_tag_names).each do |removed|
        changed = true
        Plans::LogEvent.call(plan: @plan, actor: current_user, event_type: "tag_removed", before: removed)
      end
      changed
    end

    # True when a non-folder filter narrows the workspace — the main pane
    # switches from the Drive-style level view to flat results.
    def filtered_view?
      @filter.present? || params[:tag].present? || params[:plan_type].present? ||
        @updated_window.present?
    end

    # The non-folder workspace filters. Folder scoping is separate
    # (placed_directly_in / in_folder_subtree) because the two view modes
    # apply it differently.
    def apply_workspace_filters(plans)
      plans = plans.where(plan_type_id: params[:plan_type]) if params[:plan_type].present?
      plans = plans.with_tag(params[:tag]) if params[:tag].present?
      plans = plans.where(updated_at: UPDATED_WINDOWS[@updated_window].ago..) if @updated_window
      plans
    end

    # Plans filed directly in `folder` in the viewer's library — or, at
    # root (nil), plans not filed anywhere. Root-level docs aren't a
    # special "Unfiled" category, they're just what sits at the top level,
    # like files loose in Drive's root.
    def placed_directly_in(plans, folder)
      if folder
        plans.joins(:placement)
          .where(coplan_plan_placements: { library_id: @library.id, folder_id: folder.id })
      else
        plans.where.not(id: @library.placements.select(:plan_id))
      end
    end

    # Everything under `folder` including subfolders — what filtered
    # results cover when you filter inside a folder. Folder ids come from
    # the viewer's own tree, so the placement join is already
    # library-scoped. nil folder = no narrowing.
    def in_folder_subtree(plans, folder)
      return plans unless folder

      plans.joins(:placement)
        .where(coplan_plan_placements: { folder_id: folder_subtree_ids(folder) })
    end

    # [root, ..., current] chain for the breadcrumb, walked over the
    # in-memory tree (cycle-guarded by the seen set).
    def folder_ancestry(folder)
      chain = []
      seen = Set.new
      node = folder
      while node && seen.add?(node.id)
        chain.unshift(node)
        node = @folders_by_id[node.parent_id]
      end
      chain
    end

    RECENT_LIMIT = 5
    RECENT_CANDIDATES = 30

    # "Since you last looked": plans that changed after the viewer's last
    # visit, or that they've never opened and didn't write. Derived from
    # PlanViewer.last_seen_at — recency against your own reading history,
    # not workflow state. Bounded: only the newest RECENT_CANDIDATES are
    # considered, and at most RECENT_LIMIT surface.
    # Scoped to the library being browsed, which is why the "new to you"
    # badge fires on someone else's page rather than your own: it needs
    # plans another person wrote, and with one place per plan those live on
    # their shelf, not yours.
    def load_recently_updated
      candidates = library_plans.active
        .includes(:created_by_user)
        .order(updated_at: :desc, id: :desc)
        .limit(RECENT_CANDIDATES)
      last_seen = PlanViewer.where(user: current_user, plan_id: candidates.map(&:id))
        .pluck(:plan_id, :last_seen_at).to_h

      @recent_updates = candidates.filter_map do |plan|
        seen_at = last_seen[plan.id]
        if seen_at.nil?
          # Your own unvisited plan is just a plan you made elsewhere (API,
          # agent) — not news.
          next if plan.created_by_user_id == current_user.id
          { plan: plan, badge: I18n.t("coplan.documents.messages.new_to_you") }
        elsif plan.updated_at > seen_at
          { plan: plan, badge: "updated" }
        end
      end.first(RECENT_LIMIT)
    end

    # Narrows a relation to one workspace filter. Archived plans are opt-in
    # everywhere: no filter means active plans only.
    def filtered_plans(plans, filter)
      case filter
      when "archived" then plans.archived
      when "draft", "published" then plans.active.where(visibility: filter)
      else plans.active
      end
    end

    # The editor also edits title/tags; suggestions for the tag chips —
    # reusing an existing tag beats coining a near-duplicate.
    def load_tag_suggestions
      @tag_suggestions = Coplan::Tag.order(:name).limit(200).pluck(:name)
    end

    # One grouped query per request for per-row unread badges, including
    # review nudges. Kept separate from the comment-only attention strip:
    # needs_attention because pagination frames want only this count —
    # they return before the strip renders, and building its full result
    # there would buy per-plan lookups nothing.
    def unread_by_plan
      @unread_by_plan ||= current_user.notifications.unread.group(:plan_id).count
    end

    def needs_attention
      @needs_attention ||= Notifications::NeedsAttention.call(
        user: current_user
      )
    end

    def unread_counts_for(plans)
      unread_by_plan.slice(*plans.map(&:id))
    end

    # The base relation for this view. Used by both the main-pane plan
    # lists and the sidebar counts, so folder/tag counts always match what
    # clicking through shows.
    # Every document in the library being browsed, in either sense of "in":
    # filed into one of its folders, or loose at its root — its owner's own
    # work that isn't filed anywhere.
    #
    # Bounded by what the viewer may see, so someone else's private drafts
    # never reach a list or a count. That's the only difference between
    # browsing your library and browsing anyone else's: the same page, the
    # same filters, fewer rows and fewer buttons.
    def library_plans
      visible = Plan.visible_to(current_user)
      visible.where(id: @library.placements.select(:plan_id))
        .or(visible.where(id: @library.unfiled_plans.select(:id)))
    end

    # One query for the browsed library's whole folder tree; everything
    # else (children map, subtree ids, expanded state, aggregate counts) is
    # derived in memory.
    #
    # `@library` is whatever the route resolved to — BrowseController sets
    # it before delegating here. Your own is the default, which is what the
    # legacy /plans and /library both mean.
    def load_folder_tree
      @library ||= current_user.library
      @can_write = @library.writable_by?(current_user)
      # A person and their library are one page now, so the header carries
      # identity. Nil for a non-user owner (a future team library), and
      # skipped for pagination frames, which never render the header —
      # Directory.profile_for can reach out to the host's directory.
      @owner = @library.owner
      @profile = Directory.profile_for(@owner) if @owner.is_a?(User) && !turbo_frame_request?
      @folders = @library.folders.order(:name).to_a
      @folders_by_id = @folders.index_by(&:id)
      @folder_children = @folders.group_by(&:parent_id)
      @root_folders = @folder_children[nil] || []
    end

    # Ids of a folder plus all folders nested under it, walked over the
    # in-memory tree (the visited check doubles as a cycle guard).
    def folder_subtree_ids(folder)
      ids = []
      queue = [ folder.id ]
      while (id = queue.shift)
        next if ids.include?(id)
        ids << id
        queue.concat((@folder_children[id] || []).map(&:id))
      end
      ids
    end

    # Sidebar data: folder tree counts, tag list, and type counts. Every
    # count answers "what would clicking this show?" — so each list is
    # computed with every *other* active filter applied (tag counts respect
    # the current folder/type/date, type counts respect tag/folder/date,
    # folder counts respect tag/type/date), INCLUDING the Hidden filter:
    # folder/tag/type links carry `filter` (WORKSPACE_LINK_PARAMS), so with
    # "Archived" active a folder count means "archived plans in here". All
    # from library_plans, so other users' private plans never leak
    # through counts (Plan.visible_to). Without a filter, archived plans
    # are opt-in and excluded (filtered_plans defaults to .active).
    def load_workspace_sidebar
      count_base = filtered_plans(library_plans, @filter)

      direct_counts = apply_workspace_filters(count_base)
        .joins(:placement)
        .where(coplan_plan_placements: { library_id: @library.id })
        .group("coplan_plan_placements.folder_id")
        .count
      # Displayed counts include subfolders, matching what clicking the
      # folder shows.
      @folder_counts = @folders.index_with do |folder|
        folder_subtree_ids(folder).sum { |id| direct_counts.fetch(id, 0) }
      end.transform_keys(&:id)

      # Folder nodes rendered expanded: the active folder and its ancestors.
      @open_folder_ids = Set.new
      node = @folder
      while node && @open_folder_ids.add?(node.id)
        node = @folders_by_id[node.parent_id]
      end

      tag_base = count_base
      tag_base = tag_base.where(plan_type_id: params[:plan_type]) if params[:plan_type].present?
      tag_base = tag_base.where(updated_at: UPDATED_WINDOWS[@updated_window].ago..) if @updated_window
      tag_base = in_folder_subtree(tag_base, @folder)
      @top_tags = Tag
        .joins(:plan_tags)
        .where(coplan_plan_tags: { plan_id: tag_base.select("coplan_plans.id") })
        .group("coplan_tags.id", "coplan_tags.name")
        .order(Arel.sql("COUNT(*) DESC"), "coplan_tags.name ASC")
        .limit(8)
        .count
        .map { |(_id, name), count| [ name, count ] }

      type_base = count_base
      type_base = type_base.with_tag(params[:tag]) if params[:tag].present?
      type_base = type_base.where(updated_at: UPDATED_WINDOWS[@updated_window].ago..) if @updated_window
      type_base = in_folder_subtree(type_base, @folder)
      @type_counts = type_base.where.not(plan_type_id: nil).group(:plan_type_id).count

      # Updated windows count combinatorially too — every base includes all
      # the *other* active filters, never its own dimension.
      window_base = count_base
      window_base = window_base.where(plan_type_id: params[:plan_type]) if params[:plan_type].present?
      window_base = window_base.with_tag(params[:tag]) if params[:tag].present?
      window_base = in_folder_subtree(window_base, @folder)
      @updated_counts = UPDATED_WINDOWS.to_h do |window, duration|
        [ window, window_base.where(updated_at: duration.ago..).count ]
      end
    end

    # "Needs attention" strip — see Notifications::NeedsAttention. Loading
    # it here also warms the grouped unread count behind the per-row
    # badges, so the whole page costs one extra query.
    def load_needs_attention
      needs_attention
    end

    # What changed after the viewer's last visit (see Plans::ChangedSections):
    # section keys to mark, or extensive updates to mention. Nothing on a
    # first visit — there is no earlier read to compare.
    def changed_sections_since_last_visit
      seen_at = PlanViewer.where(plan: @plan, user: current_user).pick(:last_seen_at)
      return Plans::ChangedSections::NONE if seen_at.nil?

      current = @plan.current_plan_version
      return Plans::ChangedSections::NONE if current.nil? || current.created_at <= seen_at

      base = @plan.plan_versions.where(created_at: ..seen_at).reorder(revision: :desc).first
      return Plans::ChangedSections::NONE if base.nil?

      result = Plans::ChangedSections.call(
        old_content: base.content_markdown,
        new_content: current.content_markdown
      )
      @section_updates = Plans::SectionUpdates.call(plan: @plan, keys: result.keys, since_revision: base.revision)
      result
    end

    # Looking at a plan advances your last-seen mark (so the "changed since
    # you last looked" highlights are once-only) and clears the plan's
    # unread notifications — you looked, the nudge is done.
    def record_visit
      PlanViewer.track(plan: @plan, user: current_user)
      Notifications::MarkPlanRead.call(user: current_user, plan_id: @plan.id)
    end

    # Workspace rows prefetch on hover (Turbo 8), so this GET can happen
    # with nobody looking at anything — a cursor resting on a row would
    # burn its highlights and clear its notifications. The page still
    # renders normally; the writes wait for a real visit, which
    # PlanPresenceChannel reports when the page opens. That subscribe is
    # also the only signal for a click Turbo serves from its prefetch
    # cache, where the server never sees the navigation at all.
    def prefetch_request?
      request.headers["X-Sec-Purpose"] == "prefetch"
    end

    def set_plan
      @plan = Plan.find(params[:id])
    end

    # The revision number in the URL, not a version id — see
    # BrowseController's routes. A revision nobody wrote is a 404, the same
    # as any other address that names nothing.
    def load_version(revision: params[:revision])
      first = params[:from].presence || revision
      unless [ first, revision ].all? { |value| value.to_s.match?(/\A[1-9]\d*\z/) } && first.to_i <= revision.to_i
        raise ActiveRecord::RecordNotFound
      end

      @version = @plan.plan_versions.find_by!(revision: revision)
      @first_version = @plan.plan_versions.find_by!(revision: first)
      @previous_version = @plan.plan_versions.find_by!(revision: @first_version.revision - 1) if @first_version.revision > 1

      @diff = Diffy::Diff.new(@previous_version&.content_markdown.to_s, @version.content_markdown,
        include_plus_and_minus_in_html: true, context: 3)
    end

    # 301s /plans/<uuid> onto the document's readable address, so the
    # address bar — and everything anyone copies out of it — converges
    # there. Permanent rather than temporary: the id form isn't a
    # redirect-of-the-day, it's the old name for this page.
    #
    # HTML GETs only. A Turbo Frame fetch or a JSON caller asked for this
    # exact URL and should get a response, not a hop. Every plan has a
    # readable address to go to — `slug` is NOT NULL — so this always hops.
    def redirect_to_canonical_url
      return unless request.get? && request.format.html?
      return if turbo_frame_request?

      canonical = helpers.plan_browse_path(@plan)

      # The query string comes along: `?thread=<id>` deep-links a comment
      # and `?tab=history` is itself a legacy hop onward. Dropping either
      # would turn a working link into a plain document page.
      canonical += "?#{request.query_string}" if request.query_string.present?

      redirect_to canonical, status: :moved_permanently
    end

    def broadcast_plan_update(plan)
      Broadcaster.replace_to(plan, target: "plan-header", partial: "coplan/plans/header", locals: { plan: plan })
      Broadcaster.replace_to(plan, target: "plan-nav-context", partial: "coplan/plans/nav_context", locals: { plan: plan })
    end

    # Turbo Streams for a visibility change: re-render the header (the
    # byline's Private flag) and the toolbar (whose menu offers the
    # opposite direction now) in the acting browser, and confirm with a
    # toast.
    def visibility_streams(message)
      [
        turbo_stream.replace("plan-header", partial: "coplan/plans/header", locals: { plan: @plan }),
        turbo_stream.replace("plan-toolbar", partial: "coplan/plans/toolbar", locals: { plan: @plan }),
        turbo_stream.update("plan-visibility-options", partial: "coplan/plans/visibility_options", locals: { plan: @plan }),
        toast_stream(message, "notice")
      ]
    end

    # A direct restore stays on the plan page: clear the archived banner,
    # update the byline and location link, and restore the toolbar action.
    def restore_streams(message)
      [
        turbo_stream.replace("plan-header", partial: "coplan/plans/header", locals: { plan: @plan }),
        turbo_stream.replace("plan-nav-context", partial: "coplan/plans/nav_context", locals: { plan: @plan }),
        turbo_stream.replace("plan-banner-slot", partial: "coplan/plans/banner", locals: { plan: @plan }),
        turbo_stream.replace("plan-toolbar", partial: "coplan/plans/toolbar", locals: { plan: @plan }),
        turbo_stream.update("plan-visibility-options", partial: "coplan/plans/visibility_options", locals: { plan: @plan }),
        toast_stream(message, "notice")
      ]
    end

    # Undo runs from the folder we just returned to. Replace only its row
    # page and sidebar, keeping the workspace and its scroll position intact.
    def restore_workspace_streams
      @library = @plan.library
      @folder = @plan.folder
      index
      page = render_to_string(partial: "coplan/plans/plan_page", formats: [ :html ], locals: {
        plans: @level_plans,
        plan_unread_counts: @plan_unread_counts,
        page: 1,
        has_next_page: @level_has_next_page,
        group_key: "level",
        frame_filter: nil,
        frame_folder: @folder&.id
      })

      [
        turbo_stream.remove("archive-confirmation"),
        turbo_stream.replace("plans-level-page-1", page),
        turbo_stream.replace("workspace-empty-state", helpers.tag.div(page, class: "plans-list")),
        turbo_stream.replace("workspace-sidebar", partial: "coplan/plans/sidebar", method: :morph)
      ]
    end
  end
end
