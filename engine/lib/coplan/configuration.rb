require "coplan/component_catalog"

module Coplan
  class Configuration
    def document_backend
      @document_backend || :ruby
    end

    def document_backend=(backend)
      raise ArgumentError, "Expected :ruby, :native, or :verify" unless %i[ruby native verify].include?(backend)
      @document_backend = backend
    end

    def document_write_backend
      @document_write_backend || :ruby
    end

    def document_write_backend=(backend)
      raise ArgumentError, "Expected :ruby, :native, or :verify" unless %i[ruby native verify].include?(backend)
      @document_write_backend = backend
    end

    # Independent from native reads; false preserves the reference save path.
    attr_accessor :prepare_document_writes, :async_document_updates

    attr_accessor :authenticate, :api_authenticate, :sign_in_path
    attr_accessor :ui_locales, :ui_default_locale
    # AI provider, used for plan summaries and dictated comments. Any endpoint
    # speaking the OpenAI wire protocol works — Azure OpenAI, LiteLLM, vLLM,
    # Ollama, an internal gateway — by pointing `ai_base_url` at it. With no
    # API key configured the features that need one degrade rather than raise.
    # ai_model is the fallback for every intensity; hosts can override
    # individual levels in ai_models without changing other AI calls.
    attr_accessor :ai_base_url, :ai_api_key, :ai_model, :ai_models
    # Quiet period after the latest saved edit before generating a summary.
    # Hosts can supply a duration or a number of seconds; zero disables the wait.
    attr_accessor :summary_debounce_delay
    attr_accessor :error_reporter
    attr_accessor :notification_handler
    attr_reader :notification_delivery_handlers
    # Initial external delivery jobs per person in a fixed time window.
    # nil disables the budget. Overflow remains in the inbox only.
    attr_reader :notification_fanout_limit, :notification_fanout_window

    # Lambda invoked for every analytics event tracked via
    # `Coplan::Analytics.track`. Receives (event_name, payload_hash).
    # No-op by default; hosts wire this to write to a destination
    # (MySQL events table, Snowflake, Datadog, etc.).
    #
    # The handler is called inline on the request thread and must not
    # raise — any exception is swallowed and reported via `error_reporter`
    # so a broken sink never breaks user requests. Hosts that need
    # heavyweight writes should enqueue a job from inside the handler.
    #
    # Payload always includes:
    #   :event, :timestamp, :user_id, :properties (Hash)
    #
    # Example:
    #   config.track_event = ->(event, payload) {
    #     AnalyticsEvent.create!(name: event, payload: payload)
    #   }
    attr_accessor :track_event
    attr_accessor :onboarding_banner
    attr_accessor :agent_auth_instructions
    attr_accessor :agent_curl_prefix
    attr_accessor :agent_mint_curl_prefix
    attr_accessor :agent_setup_install_command
    # Suggestions for the document editor; arbitrary existing fence info stays valid.
    attr_reader :component_catalog
    attr_accessor :components_enabled
    attr_accessor :editor_code_languages
    attr_accessor :seed_plan_types

    # Path to the partial rendered as the public landing page at "/welcome"
    # (and at "/" for users who haven't created any plans yet). Hosts override
    # this to inject deployment-specific copy, install commands, screenshots,
    # etc. — e.g. coplan-square renders a Square-flavored landing that mentions
    # `sq agents skills add coplan`.
    #
    # The engine ships a generic default at "coplan/welcome/default_landing".
    attr_accessor :landing_page_partial

    # Partial used to render the "Built for any AI agent" section of the
    # landing page. This is the single piece of the landing page that hosts
    # most often need to customize: the generic engine partial points users
    # at `/agent-instructions`, while a deployment like coplan-square wants
    # to tell its users to run `sq agents skills add coplan` instead.
    #
    # Swapping just this partial (rather than the whole landing page) lets
    # hosts customize the agents callout without duplicating the hero, the
    # how-it-works steps, or the CSS.
    #
    # The engine ships a generic default at "coplan/welcome/default_agents".
    attr_accessor :landing_agents_partial

    # VAPID (Voluntary Application Server Identification) keys for Web Push.
    # Generate once with `bundle exec rails coplan:web_push:generate_keys`.
    # Public key is shared with the browser; private key signs push messages.
    # Subject must be a mailto: or https: URL identifying who runs the server.
    # When any of these are nil, Web Push is disabled and SubscriptionsController
    # returns 503.
    attr_accessor :vapid_public_key, :vapid_private_key, :vapid_subject

    # Lambda for user search used by the /users/search endpoint (typeahead
    # for in-app pickers like @-mentions).
    # Accepts a query string, returns an array of hashes with keys:
    #   :id, :username, :name, :email, :avatar_url, :title, :team
    # Candidates must have a username matching a local user. Results use that
    # user's local ID; an external directory ID is not a Coplan reviewer ID.
    # Symbol and string keys are supported.
    # When nil (default), falls back to LIKE search on local coplan_users table.
    #
    # Example:
    #   config.user_search = ->(query) {
    #     PeopleApi.search(query).map { |p| { id: p.id, username: p.username, name: p.name, email: p.email } }
    #   }
    attr_accessor :user_search

    # Lambda for enriching profile pages from the host's people directory
    # (LDAP, a People API, ...). Receives a Coplan::User, returns a hash
    # with any of :name, :avatar_url, :title, :team, :profile_url —
    # values present override the local coplan_users columns, and
    # :profile_url adds a "view in directory" link out to the canonical
    # people page. Return nil (or omit keys) to fall back to local data.
    #
    # Called on the request thread when rendering a profile; exceptions
    # are swallowed and reported via `error_reporter`, so a flaky
    # directory degrades to the minimal local profile instead of a 500.
    # Hosts should cache inside the lambda if their directory is slow.
    #
    # Example:
    #   config.directory_profile = ->(user) {
    #     person = PeopleApi.lookup(email: user.email)
    #     {
    #       avatar_url: person.photo_url,
    #       title: person.job_title,
    #       team: person.org_name,
    #       profile_url: person.canonical_url
    #     }
    #   }
    attr_accessor :directory_profile

    # Lambda suggesting who should review a plan. Receives a Coplan::Plan
    # and returns an array of Coplan::User records, or hashes with:
    #   :user        — a Coplan::User (required)
    #   :reason      — short text shown beside the suggestion
    #   :requirement — "required" (default) or "optional"
    # The plan's references (plan.references) list every file, repository,
    # and document its content links to, which makes them a natural input
    # for ownership lookups.
    #
    # Suggestions are offered to the plan author in "Add reviewer" and at
    # GET /api/v1/plans/:id/review_requests/suggestions; nothing is
    # requested until someone acts on one. The author and people already
    # reviewing are left out. Exceptions are swallowed and reported via
    # `error_reporter`. Hosts should cache inside the lambda if their
    # source is slow.
    #
    # Example:
    #   config.suggest_reviewers = ->(plan) {
    #     plan.references.filter_map { |ref| CodeOwners.owner_for(ref.url) }
    #       .map { |owner| { user: owner, reason: "Owns linked code" } }
    #   }
    attr_accessor :suggest_reviewers

    # Lambda deciding whether the server may POST wake pings to a given
    # URL. Receives a URI, returns truthy to allow. When nil (default),
    # Coplan::WakeUrlPolicy applies: the host must resolve entirely to
    # public address space — loopback, RFC1918, link-local (cloud
    # metadata), and friends are refused. Deployments that wake agents on
    # an internal network (or dev, waking localhost) override this:
    #
    #   config.wake_url_policy = ->(uri) { uri.host.end_with?(".internal.example.com") }
    #
    # Checked both when a session registers the URL and again before every
    # POST, because DNS is allowed to change its mind in between.
    attr_accessor :wake_url_policy

    # Library handles a host wants to keep out of user hands, on top of
    # Coplan::Library::RESERVED_HANDLES. Handles live under /<handle>,
    # so they can't collide with the host's own routes — this is for
    # names the host wants to claim for itself later, or keep off a
    # public namespace.
    #
    # Example:
    #   config.reserved_handles = %w[square block official]
    attr_accessor :reserved_handles

    # The app theme everyone sees unless they pick another in Settings. One
    # of Coplan::Themes.keys. An unknown name stops boot in development and
    # test; in other environments it logs a warning and falls back to
    # "classic".
    #
    # Example:
    #   config.default_theme = "classic"
    attr_accessor :default_theme


    def initialize
      @component_catalog = ComponentCatalog.new
      @components_enabled = false
      @authenticate = nil
      @ui_locales = %i[en].freeze
      @ui_default_locale = :en
      @reserved_handles = []
      @default_theme = "classic"
      @ai_base_url = "https://api.openai.com/v1"
      @ai_api_key = nil
      @ai_model = "gpt-4o"
      @ai_models = { low: "gpt-6-luna" }
      @summary_debounce_delay = 1.minute
      @error_reporter = ->(exception, context) { Rails.error.report(exception, context: context) }
      @notification_handler = nil
      @notification_delivery_handlers = []
      @notification_fanout_limit = 300
      @notification_fanout_window = 10.minutes.to_i
      @track_event = nil
      @onboarding_banner = 'Want to upload Agentic plans? Give your agent <a href="/agent-instructions">these instructions</a>.'
      @agent_curl_prefix = 'curl -s -H "Authorization: Bearer $TOKEN"'
      @editor_code_languages = %w[text ruby javascript typescript python sql json yaml bash html css go java rust mermaid]
      @seed_plan_types = []
      @wake_url_policy = nil
      @landing_page_partial = "coplan/welcome/default_landing"
      @landing_agents_partial = "coplan/welcome/default_agents"
      @agent_auth_instructions = <<~MARKDOWN
        ## Authentication

        Your principal's long-lived API token is in `~/.config/coplan/credentials.json`:

        ```json
        {
          "base_url": "https://coplan.example.com",
          "token": "your-token-here"
        }
        ```

        - Load `token` into `$TOKEN`. Use it only to mint your session token (step 1).
        - If the file does not exist, fetch the Connecting a computer guide linked below. Run its helper and let your principal approve in their browser. The helper saves the credential; do not ask them to paste a token. Manual personal tokens remain an Advanced fallback in Settings.
        - If minting returns `401`, reconnect using the helper with `--replace`. Your principal must approve again.
        - Keep the token only in the credentials file. Do not put it in commands, other files, or comments. Use the variable.
      MARKDOWN
    end

    def notification_fanout_limit=(value)
      unless value.nil? || (value.is_a?(Integer) && value.positive?)
        raise ArgumentError, "notification_fanout_limit must be a positive integer or nil"
      end
      @notification_fanout_limit = value
    end

    def notification_fanout_window=(value)
      unless ((value.is_a?(Numeric) && value.real?) || value.is_a?(ActiveSupport::Duration)) &&
          value.to_f.finite? && value.to_f >= 1 && value.to_f == value.to_i
        raise ArgumentError, "notification_fanout_window must be a positive whole number of seconds"
      end
      @notification_fanout_window = value.to_i
    end

    def show_api_tokens?
      true
    end

    # A configured API auth hook supplies the host's own bootstrap path.
    def agent_connection_enabled?
      api_authenticate.nil?
    end

    def web_push_configured?
      vapid_public_key.present? && vapid_private_key.present? && vapid_subject.present?
    end
  end
end
