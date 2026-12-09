module Coplan
  # Serves the browsable URLs — the canonical address of everything in a
  # library, and of the person whose library it is.
  #
  #   /sam                             Sam, and Sam's library
  #   /sam/liveorder                   a folder
  #   /sam/liveorder/cart-roadmap      a document
  #   /sam/liveorder/cart-roadmap/edit redirects to inline editing
  #
  # Every prefix is a real page, so trimming a segment off any URL walks
  # you up the tree. One action serves all of them because they are one
  # thing — a place in a library, and the pages belonging to what's there
  # — and which of them a path names isn't knowable until the segments are
  # resolved against the database.
  #
  # Inherits PlansController to reuse the workspace index and the document
  # views wholesale rather than duplicating (or prematurely extracting)
  # ~250 lines of interdependent loading. The action is named `browse`, not
  # `show`, so the inherited `before_action :set_plan, only: [:show, ...]`
  # doesn't fire on a path that has no plan id in it.
  class BrowseController < PlansController
    # A document's sub-pages: the `page` a route supplied, mapped to the
    # inherited action that renders it and the template it renders.
    # Anything not in here is a plain document page.
    PAGES = {
      "edit" => { action: :redirect_legacy_edit },
      "history" => { action: :history, template: "coplan/plans/history" },
      "version" => { action: :version, template: "coplan/plan_versions/show" },
      # A bare fragment: the history page loads it into a turbo-frame.
      "version_diff" => { action: :version_diff, template: "coplan/plan_versions/diff", layout: false }
    }.freeze

    def browse
      result = resolve

      # A tail only names an action when it hangs off a document. On
      # `/sam/notes/history`, where "notes" is a folder, "history" is a
      # document slug (or nothing) — so put the path back together and
      # resolve it as a place.
      if page && !result.plan
        # Reassembled before `page` goes, because the tail is derived from
        # it: delete first and there's nothing left to put back, so the
        # folder resolves a second time and a plan actually named "edit"
        # never gets found.
        whole_path = [ params[:slug_path], *page_tail ].compact_blank.join("/")
        params.delete(:page)
        result = resolve(slug_path: whole_path)
      end
      return render_not_found unless result.found?

      # A stale-but-recognizable path: 301 so the address bar, and
      # everything copied out of it, converges on the current URL. The
      # sub-page tail rides along — someone who asked for a moved
      # document's editor wants the editor, not the document.
      if result.redirect_to_path.present?
        destination = path_to_url([ result.redirect_to_path, *page_tail ].compact_blank.join("/"))
        destination += "?#{request.query_string}" if request.query_string.present?
        return redirect_to destination, status: :moved_permanently
      end

      result.plan ? render_plan(result.plan) : render_library(result.library, result.folder)
    end

    def favorites
      @library = current_user.library
      unless params[:handle] == @library.handle
        return render_not_found unless resolve(slug_path: nil).library == @library

        return redirect_to browse_favorites_path(handle: @library.handle), status: :moved_permanently
      end

      no_store
      @viewing_favorites = true
      @breadcrumbs = []
      load_folder_tree
      load_folder_navigation(library_plans.active)
      @favorite_plans = PlanFavorite.plans_for(current_user)
      @plan_unread_counts = unread_counts_for(@favorite_plans)
      render "coplan/favorites/index"
    end

    # The raw source form of a document's readable URL. This intentionally
    # goes through the same resolver and policy as the HTML reader, so a
    # renamed or moved plan keeps redirecting to its one canonical address.
    def markdown
      result = resolve
      return head :not_found unless result.found?

      if result.redirect_to_path.present?
        return redirect_to "#{path_to_url(result.redirect_to_path)}.md",
          status: :moved_permanently
      end

      return head :not_found unless result.plan

      authorize!(result.plan, :show?)
      render plain: result.plan.current_content.to_s, content_type: "text/markdown"
    end

    private

    def resolve(slug_path: params[:slug_path])
      Urls::Resolve.call(handle: params[:handle], slug_path: slug_path)
    end

    def page
      PAGES[params[:page]]
    end

    # The segments a sub-page route consumed, so a path that turns out not
    # to name one can be reassembled.
    def page_tail
      case params[:page]
      when "edit" then [ "edit" ]
      when "history" then [ "history" ]
      when "version" then [ "history", params[:revision] ]
      when "version_diff" then [ "history", params[:revision], "diff" ]
      else []
      end
    end

    def render_plan(plan)
      @plan = plan
      authorize!(@plan, :show?)
      target = page || { action: :show, template: "coplan/plans/show" }
      Documents.for_plan(plan, :read) do
        send(target[:action])
        render target[:template], layout: target.fetch(:layout, true) unless performed?
      end
    end

    def redirect_legacy_edit
      authorize!(@plan, :edit_content?)
      redirect_to helpers.plan_browse_path(@plan, edit: 1), status: :moved_permanently
    end

    # Every library renders the same page. What you can do to what's in it
    # is a question for the buttons — Library#writable_by?, surfaced to the
    # views as @can_write — not a question of which view to render. A
    # separate read-only page was the thing that made someone else's
    # library feel like a different, lesser app: no filters, no folder
    # counts, no "since you last looked".
    #
    # The resolved folder is handed to `index` directly: a folder is a
    # place with an address, so it never travels as a query param.
    def render_library(library, folder)
      authorize!(library, :show?)
      @library = library
      @folder = folder
      index
      render "coplan/plans/index" unless performed?
    end

    def path_to_url(path)
      handle, _, rest = path.partition("/")
      rest.present? ? browse_path(handle: handle, slug_path: rest) : browse_library_path(handle: handle)
    end
  end
end
