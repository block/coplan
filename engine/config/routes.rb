require "coplan/component_frame"
require "coplan/component_assets"

Coplan::Engine.routes.draw do
  # --- The shape of this file ----------------------------------------
  #
  # People are the root namespace. A handle is a top-level segment, so a
  # document's address reads like the person whose library it's in:
  #
  #   /sam                               Sam, and Sam's library
  #   /sam/liveorder                     a folder
  #   /sam/liveorder/cart-state-machine  a document
  #
  # Every prefix is a real page, so trimming a segment walks up the tree.
  #
  # Everything that isn't a place lives under `_`: settings, search, the
  # id-based mutation endpoints, and whatever gets added next. That single
  # character is the whole reservation — a handle can never *be* `_`,
  # because slug rules strip non-alphanumerics (Coplan::Slug), so the split
  # is structural rather than a list someone has to remember to update.
  # `_` is reserved inside a library too (/sam/_/…), by the same mechanism,
  # so library-scoped pages have somewhere to go that can't collide with a
  # folder name.
  #
  # The legacy block near the bottom is the one fixed list, frozen at the
  # paths that shipped before this. It can shrink; it never has to grow.
  #
  # Order matters: the `:handle` routes at the very bottom are a catchall,
  # so everything else has to be declared above them.

  # Handles are ASCII slugs, so they never contain a dot. That's what keeps
  # file-like root paths (llms.txt, the service worker) out of the catchall
  # without needing to enumerate them.
  handle = /[a-z0-9][a-z0-9-]*/

  # A 301 that survives being mounted somewhere other than "/".
  legacy = ->(to) { redirect(status: 301) { |_params, req| "#{req.script_name}#{to}" } }

  # --- App machinery -------------------------------------------------
  #
  # Path-only scope: helper names stay unprefixed, so `settings_path`,
  # `publish_plan_path` and the rest read the same at every call site.
  scope "_" do
    get "analytics", to: "admin/analytics#show", as: :analytics
    get "component-frame", to: Coplan::ComponentFrame, as: :component_frame
    get "not-found", to: "errors#not_found", as: :not_found
    # Setup guidance is an app page, not a person's library. Keep its helper
    # unprefixed while reserving the URL outside the handle namespace.
    get "agent/setup", to: "agent/setup#show", as: :agent_setup
    get "agent/connect", to: "agent/connections#show", as: :agent_connect
    post "agent/connect", to: "agent/connections#update"
    get "agent/instructions", to: "agent_instructions#reference", as: :agent_instructions_reference

    # Id-based mutations, and nothing else. A document's pages all hang off
    # its readable address (see the browse routes at the bottom); what's
    # left here is the machinery behind the buttons on them, which is
    # keyed by id because a button doesn't need a readable URL.
    #
    # `:update` is what keeps the `plan_path` helper — the PATCH target for
    # the title-and-tags form.
    resources :plans, only: [ :new, :create, :update ] do
      post :preview_draft, on: :collection
      get :editor_state, on: :member
      get :writing_provenance, on: :member
      get :content_body, on: :member
      get :comments_body, on: :member
      post :editor_lease, on: :member
      delete :editor_lease, on: :member
      patch :publish, on: :member
      patch :hide, on: :member
      patch :archive, on: :member
      patch :unarchive, on: :member
      patch :toggle_checkbox, on: :member
      patch :move_to_folder, on: :member
      patch :update_content, on: :member
      post :preview, on: :member
      resource :favorite, only: [ :create, :update, :destroy ]
      resources :references, controller: "references", only: [ :create, :destroy ]
      resources :attachments, controller: "attachments", only: [ :create, :destroy ]
      # Cleans up a spoken remark and works out which passage it was about;
      # see DictationsController.
      resources :dictations, only: [ :create ]
      resources :review_requests, only: [ :index, :create, :update, :destroy ] do
        patch :settings, on: :collection
        get :suggestions, on: :collection
        post :respond, on: :member
        get :compare, on: :member
      end
      resources :comment_threads, only: [ :create ] do
        member do
          patch :resolve
          patch :reopen
        end
        resources :comments, only: [ :create, :update, :destroy ] do
          get :snapshot, on: :member
          # Sets the signed-in person's reaction of one kind on or off.
          resource :reactions, only: [ :update ], controller: "comment_reactions"
        end
      end
    end

    namespace :settings do
      root "settings#index"
      resources :tokens, only: [ :index, :create, :destroy ]
      get "agent_sessions", to: "tokens#sessions"
      patch "language", to: "settings#update_language"
      patch "theme", to: "settings#update_theme"
      patch "app_theme", to: "settings#update_app_theme"
      patch "voice_hotkey", to: "settings#update_voice_hotkey"
    end

    # Web folder creation (sidebar "New folder" input), reparenting (drag
    # a folder onto a folder), and deleting an empty folder. Rename goes
    # through the API or admin for now.
    resources :folders, only: [ :create, :update, :destroy ]

    # Every library you can see. Id-based library links land here too, and
    # 301 onward to the handle form.
    get "libraries", to: "libraries#index", as: :browse_root
    resources :libraries, only: [ :show ]
    get "library", to: "libraries#mine", as: :my_library
    get "favorites", to: "browse#favorites", as: :favorites

    resources :users, only: [] do
      get :search, on: :collection
    end

    resources :notifications, only: [ :index, :show ] do
      member do
        patch :mark_read
      end
      collection do
        post :mark_all_read
        post :mark_plan_read
      end
    end

    # Web Push subscription management. Endpoint URLs come from the browser's
    # PushManager and uniquely identify a (browser, device, app) tuple per user.
    scope :web_push, module: "web_push", as: :web_push do
      resource :subscription, only: [ :show, :create, :destroy ], controller: "subscriptions"
      # Turbo-frame target for the per-device list on the Settings page.
      # Reloaded by the settings Stimulus controller after enable/disable so
      # the list reflects the new browser without a full page refresh.
      get "devices", to: "subscriptions#devices", as: :devices
    end

    get "home", to: "home#show", as: :home
    get "welcome", to: "welcome#show", as: :welcome
    get "search", to: "search#index", as: :search
  end

  # --- Root-level by necessity ---------------------------------------

  # The agent API is an external contract with published paths; moving it
  # under `_` would break every caller for no gain.
  namespace :api do
    namespace :v1 do
      resources :tags, only: [ :index ]
      # Plan-type catalog (with templates) — agents read this before
      # creating a plan; see the Create Plan section of /agent-instructions.
      resources :plan_types, only: [ :index ]
      resources :embed_domains, only: [ :index ]
      resources :folders, only: [ :index, :create, :update, :destroy ]

      # The agent organization API: overview (show), bulk read (contents),
      # bulk write (organize), audit log (events). The bare /library routes
      # are the caller's own library, no id needed.
      resources :libraries, only: [ :index, :show ] do
        member do
          get :contents
          get :events
          post :organize
        end
      end
      get "library", to: "libraries#show", as: :own_library
      get "library/contents", to: "libraries#contents", as: :own_library_contents
      get "library/events", to: "libraries#events", as: :own_library_events
      post "library/organize", to: "libraries#organize", as: :own_library_organize

      resources :plans, only: [ :index, :show, :create, :update ] do
        get :resolve, on: :collection
        resources :review_requests, only: [ :index, :create, :update, :destroy ] do
          get :suggestions, on: :collection
          post :respond, on: :member
        end
        get :versions, on: :member
        get "versions/:version_id", on: :member, action: :version, as: :version
        get :locations, on: :member
        get :comments, on: :member
        get :snapshot, on: :member
        get :review_evidence, on: :member
        get :writing_provenance, on: :member
        resource :content, only: [ :update ], controller: "content"
        resource :lease, only: [ :create, :update, :destroy ], controller: "leases"
        resources :operations, only: [ :create ]
        resources :sessions, only: [ :create, :show ], controller: "sessions" do
          post :commit, on: :member
        end
        resources :comments, only: [ :create, :show ], controller: "comments" do
          post :reply, on: :member
          patch :resolve, on: :member
        end
        get "comments/:id/attachments/:type", to: "comments#attachment", as: :comment_attachment,
          constraints: { type: /component_snapshot/ }
        get "comments/:id/snapshot", to: "comments#attachment", as: :comment_snapshot
        # Presence/state for an agent working this plan (drives the
        # "Claude is editing…" pill and subscribes the token to events).
        resource :agent_session, only: [ :create, :update, :destroy ], controller: "agent_sessions"
        # Deletes an individual comment (by comment ID, not thread ID).
        # Distinct from the routes above, which key off thread ID.
        delete "comments/:id/delete", to: "comments#destroy", as: :destroy_comment
        resources :references, only: [ :index, :create, :destroy ]
        resources :attachments, only: [ :index, :create, :destroy ]
      end
      resources :references, only: [] do
        get :search, on: :collection
      end

      # Agent event inbox — pull-based (long-poll or SSE) so agents on
      # laptops behind NAT can hear about comments the moment they land.
      scope :agent do
        get "events", to: "agent_events#index", as: :agent_events
        post "events/ack", to: "agent_events#ack", as: :agent_events_ack
      end

      # Mint a short-lived session token — the one API call that accepts
      # the host's request auth alone, since it is how an agent gets the
      # Bearer token every other call requires. DELETE revokes whichever
      # token authenticated the request.
      resources :tokens, only: [ :create ]
      post "agent_connections", to: "agent_connections#create"
      post "agent_connections/token", to: "agent_connections#token"
      delete "tokens/current", to: "tokens#destroy", as: :revoke_current_token
    end
  end

  # The agent-side scripts, downloadable with curl — the setup section of
  # /agent-instructions points agents here. format: false so the ".rb" of
  # coplan_session.rb reaches the controller instead of being peeled off
  # as a format. Root-level for the same reason as agent-instructions:
  # it's a published address.
  get "agent-tools/:tool", to: Coplan::ComponentAssets, format: false,
    constraints: { tool: /components\.js|button\.html|payment-retry\.html/ }
  get "agent-tools/:tool", to: "agent_tools#show", as: :agent_tool,
    format: false, constraints: { tool: /[A-Za-z0-9_.-]+/ }

  # The published entry point for agents — it's in every API response, in
  # llms.txt, and in whatever config people have already pasted it into.
  # Same argument as the API above: an external contract stays where it was.
  get "agent-instructions", to: "agent_instructions#show", as: :agent_instructions
  # Topic guides, fetched on demand so the primer stays small (an agent
  # only spends context on live sessions or slide decks when it needs
  # them). The organizing name predates the glob; library API responses
  # link it.
  get "agent-instructions/organizing", to: "agent_instructions#guide", defaults: { guide: "organizing" },
    as: :agent_instructions_organizing
  get "agent-instructions/*guide", to: "agent_instructions#guide", as: :agent_instructions_guide

  # Convention puts this at the root, like robots.txt.
  get "llms.txt", to: "llms#show", as: :llms_txt

  # Service worker — served from a route (not the asset pipeline) so it has
  # a stable URL the browser can update in place. This one *has* to stay at
  # the root: a worker's scope is the directory it's served from, and push
  # notifications need to focus and navigate any tab, not just /_/*.
  get "coplan_service_worker.js", to: "service_workers#show", as: :service_worker

  # --- Legacy paths --------------------------------------------------
  #
  # The addresses that shipped before people became the root namespace.
  # This is the whole reserved list, and it's frozen: anything new goes
  # under `_`, which costs no handle. The price is that nobody can have
  # the handle "settings" or "plans", which seems survivable.
  # Most of these reuse the controllers they always pointed at, because
  # those already 301 onward — a document at /plans/<uuid> converges on its
  # readable address whether you arrived by the old path or the new one.
  scope as: :legacy do
    # Your workspace was /plans. It's your library now.
    get "plans", to: "libraries#mine"
    get "library", to: "libraries#mine"
    # PlansController#show 301s onto the readable address — every document
    # has one, so this always converges.
    get "plans/:id", to: "plans#show", as: :plan
    # A person's page and their library are the same page now. :id is a
    # username or a user id; usernames may contain dots, so the constraint
    # keeps Rails from peeling ".l" off "hampton.l" as a format.
    get "people/:id", to: "profiles#show", as: :person, constraints: { id: %r{[^/]+} }
    # LibrariesController#show 301s onward, ?folder=<id> and all.
    get "libraries/:id", to: "libraries#show", as: :library_by_id
    get "libraries", to: legacy.call("/_/libraries"), as: :libraries

    get "settings", to: legacy.call("/_/settings"), as: :settings
    get "settings/*rest", to: redirect(status: 301) { |p, r| "#{r.script_name}/_/settings/#{p[:rest]}" }, as: :settings_page
    get "search", to: legacy.call("/_/search"), as: :search
    get "notifications", to: legacy.call("/_/notifications"), as: :notifications
    get "notifications/*rest", to: redirect(status: 301) { |p, r| "#{r.script_name}/_/notifications/#{p[:rest]}" }, as: :notification_page
    get "home", to: legacy.call("/_/home"), as: :home
    get "welcome", to: legacy.call("/_/welcome"), as: :welcome
  end

  root "welcome#show"

  # --- People, and everything in their libraries ----------------------
  #
  # The catchall. `format: false` on the globs, or a document slug like
  # "pricing-v1.2" would have its tail parsed as a format.
  #
  # A folder can never be named `_` (Coplan::Slug strips it), so
  # library-scoped views under `/:handle/_/…` cannot collide with folders.
  get ":handle/_/favorites", to: "browse#favorites", as: :browse_favorites, constraints: { handle: handle }

  # A document's own pages hang off its address, so trimming the tail
  # walks back to the document — the same property every other prefix in
  # this scheme has. They're unambiguous by construction: a document has
  # no children, so a segment following one can only name an action.
  #
  # All four land on `browse#browse`, which resolves the path once and
  # then dispatches on `page`. When the tail turns out *not* to hang off a
  # document — `/sam/notes/history`, where "notes" is a folder — it gets
  # put back together and resolved as a place, so a plan someone titled
  # "History" keeps its address.
  #
  # Versions are addressed by revision, not id: it's the number already on
  # screen in the history list, and it nests under the page that lists it.
  # A root-mounted engine must pass attachment URLs through to the host's
  # Active Storage routes instead of treating "rails" as a library handle.
  constraints ->(request) { !request.path_info.start_with?("#{ActiveStorage.routes_prefix}/") } do
    # A document's source, at the same readable address with a file
    # extension. Declare it ahead of the catchall so `.md` is syntax, not
    # part of the document slug.
    get ":handle/*slug_path.md", to: "browse#markdown", as: :browse_markdown,
      format: false, constraints: { handle: handle }
    get ":handle/*slug_path/edit", to: "browse#browse", as: :browse_edit,
      defaults: { page: "edit" }, format: false, constraints: { handle: handle }
    get ":handle/*slug_path/history", to: "browse#browse", as: :browse_history,
      defaults: { page: "history" }, format: false, constraints: { handle: handle }
    get ":handle/*slug_path/history/:revision", to: "browse#browse", as: :browse_version,
      defaults: { page: "version" }, format: false,
      constraints: { handle: handle, revision: /\d+/ }
    get ":handle/*slug_path/history/:revision/diff", to: "browse#browse", as: :browse_version_diff,
      defaults: { page: "version_diff" }, format: false,
      constraints: { handle: handle, revision: /\d+/ }

    get ":handle", to: "browse#browse", as: :browse_library, constraints: { handle: handle }
    get ":handle/*slug_path", to: "browse#browse", as: :browse, format: false, constraints: { handle: handle }
  end
end
