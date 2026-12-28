require "uri"
require "coplan/performance_document"

module Coplan
  # A deterministic, idempotent dataset for exercising Coplan's development UI.
  # Existing seed documents keep local content edits; missing records are restored
  # on the next run and seed-owned metadata remains consistent.
  module DevelopmentSeed
    module_function

    DEFAULT_EMAIL = "hampton@example.com".freeze
    CONTENT_ROOT = File.expand_path("../../db/demo/content", __dir__).freeze

    USERS = [
      { key: "hampton", name: "Hampton", title: "Demo owner", team: "Collaboration", admin: true },
      { key: "alex", name: "Alex Morgan", title: "Staff Engineer", team: "Platform", admin: true },
      { key: "mateo", name: "Mateo García", title: "Mobile Engineer", team: "Checkout" },
      { key: "aiko", name: "Aiko Tanaka", title: "Site Reliability Engineer", team: "Reliability" },
      { key: "noura", name: "Noura Haddad", title: "Security Engineer", team: "Trust" },
      { key: "sam", name: "Sam Chen", title: "Backend Engineer", team: "Orders" }
    ].freeze

    # Keep demo documents varied without inventing another set of types. A
    # fresh development install should offer the same chooser as a host that
    # loaded only the engine's shipped defaults.
    DEMO_TYPE_TO_DEFAULT = {
      "General" => "General",
      "RFC" => "Exploration",
      "Design Doc" => "Engineering Design",
      "ADR" => "Engineering Design",
      "Product Brief" => "Project 1-Pager",
      "Runbook" => "Technical Documentation",
      "Research Note" => "Research",
      "Roadmap" => "Implementation Plan",
      "Presentation" => "Presentation",
      "Scratchpad" => "Scratchpad", "PRD" => "PRD", "Test Plan" => "Test Plan", "Handoff" => "Handoff"
    }.freeze

    # The browsable-URL showcase renames one folder and retitles one
    # document, so a freshly seeded app has real aliases to follow at the root.
    # Both steps are guarded on these values and no-op on re-seed.
    RENAMED_FOLDER_FROM = "Order platform".freeze
    RENAMED_FOLDER_TO = "LiveOrder".freeze
    RETITLED_DOCUMENT_FROM = "LiveOrder pricing rules v1".freeze
    RETITLED_DOCUMENT_TO = "LiveOrder pricing rules".freeze
    PRIVATE_RETITLED_DOCUMENT_FROM = "Untitled thoughts on activation".freeze
    PRIVATE_RETITLED_DOCUMENT_TO = "Thoughts on activation".freeze

    # Left unfiled by DOCUMENTS so the agent organize run below has real
    # work to do. See seed_agent_organization_run.
    AGENT_ORGANIZED_KEYS = %w[agent-pick-metrics agent-pick-postmortem agent-pick-vendors].freeze

    PERFORMANCE_DOCUMENTS = PerformanceDocument::SIZES.keys.map do |size|
      { key: "performance-#{size}", author: "hampton", type: "Design Doc", title: "Large document — #{size}",
        tags: %w[demo performance], visibility: "published", folder: "Demo content/Performance",
        group: "Performance", performance_size: size, showcase: "Unicode, tables, component source, and three checkpoint discussions" }
    end.freeze

    DOCUMENTS = [
      { key: "usage-week", author: "hampton", type: "Roadmap", title: "Coplan pilot: the first week",
        tags: %w[demo analytics], visibility: "published", folder: "Demo content/Usage", group: "More documents", writing_source: "human",
        showcase: "Six days of simulated edits by people, Claude, and Codex. Inspect the daily breakdown in Usage analytics" },
      { key: "deleted-comments", author: "hampton", type: "General", title: "Comments: soft deletion and admin retention",
        tags: %w[demo comments], visibility: "published", folder: "Demo content/Discussions", group: "Discussions",
        showcase: "A deleted comment stays hidden in the discussion while admins can inspect its retained text and explicitly delete it permanently" },
      { key: "document-title", author: "hampton", type: "General", title: "One document, one title",
        tags: %w[demo editing], visibility: "published", folder: "Demo content/Rich text", group: "Tables and rich text",
        showcase: "Edit the opening title; autosave keeps its URL stable until Done. Backspace and formatting cannot remove the title block." },
      { key: "writing-legacy-unknown", author: "hampton", type: "General", title: "Writing sources: early history is unknown",
        tags: %w[demo provenance], visibility: "published", folder: "Demo content/Writing sources", group: "Writing sources", writing_source: "legacy_unknown",
        showcase: "Early human-labeled API history repaired as Unknown; no agent identity is invented" },
      { key: "writing-legacy", author: "hampton", type: "General", title: "Writing sources: rebuilt editor history",
        tags: %w[demo provenance], visibility: "published", folder: "Demo content/Writing sources", group: "Writing sources", writing_source: "legacy",
        showcase: "Historical editor input rebuilt as human written; later pasted input stays Unknown" },
      { key: "writing-human", author: "hampton", type: "General", title: "Writing sources: human written",
        tags: %w[demo provenance], visibility: "published", folder: "Demo content/Writing sources", group: "Writing sources", writing_source: "human",
        showcase: "Person icon; recorded human input throughout" },
      { key: "writing-moved", author: "hampton", type: "General", title: "Writing sources: moved paragraphs keep their author",
        tags: %w[demo provenance], visibility: "published", folder: "Demo content/Writing sources", group: "Writing sources", writing_source: "human",
        showcase: "Hampton's architecture section keeps its original author after separate cut and paste autosaves; inspect writing and history" },
      { key: "writing-ai", author: "hampton", type: "General", title: "Writing sources: AI written",
        tags: %w[demo provenance], visibility: "published", folder: "Demo content/Writing sources", group: "Writing sources", writing_source: "ai",
        showcase: "Robot icon; Claude Code attribution; inspect the source of each word" },
      { key: "writing-unknown", author: "hampton", type: "General", title: "Writing sources: pasted or unknown",
        tags: %w[demo provenance], visibility: "published", folder: "Demo content/Writing sources", group: "Writing sources", writing_source: "unknown",
        showcase: "Unknown origin with a known human contributor" },
      { key: "writing-mixed", author: "hampton", type: "General", title: "Writing sources: people, agents, and paste",
        tags: %w[demo provenance], visibility: "published", folder: "Demo content/Writing sources", group: "Writing sources", writing_source: "mixed",
        showcase: "All three categories; source highlights and a subsequent agent contribution" },
      { key: "writing-word-edit", author: "hampton", type: "General", title: "Writing sources: one word changes the meaning",
        tags: %w[demo provenance], visibility: "published", folder: "Demo content/Writing sources", group: "Writing sources", writing_source: "ai",
        showcase: "Hover the human-added word not to see Hampton, version, and time" },
      { key: "diagram-script", author: "hampton", type: "Design Doc", title: "Diagrams from arrows",
        tags: %w[demo diagrams javascript], visibility: "published", folder: "Demo content/Diagrams", group: "Diagrams",
        showcase: "Change the winner of a seat reservation race, compare delivery rules, follow state paths and open an event bus" },
      { key: "diagram-systems", author: "hampton", type: "Design Doc", title: "Payment systems lab",
        tags: %w[demo diagrams javascript], visibility: "published", folder: "Demo content/Diagrams", group: "Diagrams",
        showcase: "Switch payment outcomes, inspect a gateway, follow retries and explore infrastructure, swimlanes and custom SVG cards" },
      { key: "diagram-gallery", author: "hampton", type: "Design Doc", title: "Diagrams in motion",
        tags: %w[demo diagrams javascript], visibility: "published", folder: "Demo content/Diagrams", group: "Diagrams",
        showcase: "Trace a payment across the cloud boundary, step through a retry, and watch a live event fan out to six consumers" },
      { key: "diagram-comments", author: "hampton", type: "Design Doc", title: "Flowchart: comment on nodes and connections",
        tags: %w[demo diagrams], visibility: "published", folder: "Demo content/Diagrams", group: "Diagrams",
        showcase: "Flowchart with seeded node and edge discussions; press C to select an element" },
      { key: "entity-relationships", author: "hampton", type: "Design Doc", title: "Entity relationships: workspaces and invitations",
        tags: %w[demo diagrams], visibility: "published", folder: "Demo content/Diagrams", group: "Diagrams",
        showcase: "Mermaid ER diagram; whole-diagram commenting" },
      { key: "class-model", author: "hampton", type: "Design Doc", title: "Class diagram: delivery adapters",
        tags: %w[demo diagrams], visibility: "published", folder: "Demo content/Diagrams", group: "Diagrams",
        showcase: "Mermaid class diagram; whole-diagram commenting" },
      { key: "comment-reactions", author: "hampton", type: "Design Doc", title: "Discussions: react to comments",
        tags: %w[demo comments], visibility: "published", folder: "Demo content/Discussions", group: "Discussions",
        showcase: "Threads with reactions; yours are pressed in blue, hover a chip to see who reacted, add one with the smiley button" },
      { key: "collapsed-discussions", author: "hampton", type: "Research Note", title: "Collapsed sections: discussions in the appendix",
        tags: %w[demo comments], visibility: "published", folder: "Demo content/Discussions", group: "Discussions",
        showcase: "Collapsed sections count the open discussions they hide, one of them nested; select a count, press j, follow a link, or open a section to reach them" },
      { key: "single-slide", author: "hampton", type: "Presentation", title: "One slide: the workspace launch decision",
        tags: %w[demo slides], visibility: "published", folder: "Demo content/Presentations", group: "Presentations",
        showcase: "One-slide presentation with speaker notes" },
      { key: "mixed-slides", author: "hampton", type: "Presentation", title: "Mixed document: prose and two embedded decks",
        tags: %w[demo slides], visibility: "published", folder: "Demo content/Presentations", group: "Presentations",
        showcase: "Prose before, between, and after two decks; diagrams, code, tables, and notes" },
      { key: "discussion-margins", author: "hampton", type: "Design Doc", title: "Discussion margins: crowded lines and slide navigation",
        tags: %w[demo collaboration], visibility: "published", folder: "Demo content/Rich text", group: "Tables and rich text",
        showcase: "Nearby discussions, multiple participants, resolved threads, and scrollable slides; avatars show starters, not unread state" },
      { key: "reference-gallery", author: "hampton", type: "General", title: "References: every supported reference type",
        tags: %w[demo references], visibility: "published", folder: "Demo content/References", group: "References",
        showcase: "Coplan document, repository, pull request, external document, web link, footnote, and named citation" },
      { key: "api-comment-anchors", author: "hampton", type: "Research Note", title: "API comments: Markdown quotes and visible fallbacks",
        tags: %w[demo tables], visibility: "published", folder: "Demo content/Rich text", group: "Tables and rich text",
        showcase: "API-style text anchors across inline code and table rows; Comments fallback for hidden source" },
      { key: "rendered-comment-anchors", author: "hampton", type: "Research Note", title: "Comment anchors: repeated words and hidden notes",
        tags: %w[demo comments], visibility: "published", folder: "Demo content/Discussions", group: "Discussions",
        showcase: "Select the in either sentence and comment; hidden speaker notes and link destinations must not shift its pin" },
      { key: "table-gallery", author: "hampton", type: "Research Note", title: "Tables: cells, links, empty values, and wide data",
        tags: %w[demo tables], visibility: "published", folder: "Demo content/Rich text", group: "Tables and rich text",
        showcase: "Cell discussion, repeated labels, empty cells, links, and a wide expandable table" },
      { key: "formatting-gallery", author: "hampton", type: "General", title: "Rich text: headings, tasks, code, quotes, and footnotes",
        tags: %w[demo markdown], visibility: "published", folder: "Demo content/Rich text", group: "Tables and rich text",
        showcase: "Markdown formatting, editable template notes hidden while reading, reversible bullet typing, list exit, task toggles, code languages, image, mention, and footnotes" },
      { key: "comment-links", author: "hampton", type: "General", title: "Comments: link selected text",
        tags: %w[demo comments], visibility: "published", folder: "Demo content/Rich text", group: "Tables and rich text",
        showcase: "In-app URL field with Cmd/Ctrl+K, URL paste over selected text, cancellation, undo, and escaped link labels" },
      { key: "reading-specimen", author: "hampton", type: "Design Doc", title: "Reading specimen: webhook delivery through a durable outbox",
        tags: %w[demo markdown reading], visibility: "published", folder: "Demo content/Rich text", group: "Tables and rich text",
        showcase: "A realistic agent-drafted design doc for judging reading: common Markdown elements, SQL, Ruby, YAML, and diff code, a long scrolling line, two Mermaid diagrams, and open, answered, resolved, diagram, table-cell, and general discussions. On a wide screen, drag the right edge to resize and open a margin discussion" },
      { key: "image-resizing", author: "hampton", type: "General", title: "Images: resize and snap to full width",
        tags: %w[demo images editor], visibility: "published", folder: "Demo content/Rich text", group: "Tables and rich text",
        showcase: "Drop or paste files to upload and embed; duplicate drops reuse existing files; image resizing, wrapping, undo, and snap to full width" },
      { key: "file-uploads", author: "hampton", type: "General", title: "Files: upload once, embed anywhere",
        tags: %w[demo files editor], visibility: "published", folder: "Demo content/Rich text", group: "Tables and rich text",
        showcase: "Drop images and files, repeat a drop to reuse storage, keep separate embeds, and undo without deleting attachments" },
      { key: "nested-outline", author: "hampton", type: "Design Doc", title: "Nested outline: a ten-part service review",
        tags: %w[demo navigation], visibility: "published", folder: "Demo content/Rich text", group: "Tables and rich text",
        showcase: "Ten numbered sections with sub-sections; the outline folds them, unfolds where you read, and totals discussions inside folded sections" },
      { key: "callout-gallery", author: "hampton", type: "Design Doc", title: "Callouts: notes, tips, and warnings",
        tags: %w[demo markdown], visibility: "published", folder: "Demo content/Rich text", group: "Tables and rich text",
        showcase: "All six callout types including Summary, a custom label, a list and code inside a callout, and plain quotes for comparison; comment on callout text or edit it in Editor" },
      { key: "interactive-components", author: "hampton", type: "Design Doc", title: "Interactive components: checkout retries",
        tags: %w[demo diagrams javascript], visibility: "published", folder: "Demo content/Diagrams", group: "Diagrams",
        showcase: "A checkout flow and a live retry simulator with point and area annotations on the live view" },
      { key: "component-stress-lab", author: "hampton", type: "Design Doc", title: "Component stress lab",
        tags: %w[demo diagrams performance], visibility: "published", folder: "Demo content/Diagrams", group: "Diagrams",
        showcase: "An SVG service map with up to 384 services and 1,344 routes, and a canvas simulation with up to 8,388,608 queue updates" },
      { key: "math-gallery", author: "hampton", type: "Research Note", title: "Math: estimating a retry budget",
        tags: %w[demo markdown math], visibility: "published", folder: "Demo content/Rich text", group: "Tables and rich text",
        showcase: "LaTeX math typeset with KaTeX: inline, display, a math fence, math in lists and tables, dollar amounts that stay text, and invalid math shown as source" },
      { key: "type-scratchpad", author: "hampton", type: "Scratchpad", title: "Scratchpad: workspace naming ideas",
        tags: %w[demo types], visibility: "published", folder: "Demo content/Plan types", group: "Plan type examples" },
      { key: "type-prd", author: "hampton", type: "PRD", title: "PRD: workspace invitations",
        tags: %w[demo types], visibility: "published", folder: "Demo content/Plan types", group: "Plan type examples" },
      { key: "type-test-plan", author: "hampton", type: "Test Plan", title: "Test plan: invitation acceptance",
        tags: %w[demo types], visibility: "published", folder: "Demo content/Plan types", group: "Plan type examples" },
      { key: "type-handoff", author: "hampton", type: "Handoff", title: "Handoff: invitation delivery operations",
        tags: %w[demo types], visibility: "published", folder: "Demo content/Plan types", group: "Plan type examples" },
      { key: "type-implementation-plan", author: "hampton", type: "Roadmap", title: "Implementation plan: invitation rollout",
        tags: %w[demo types], visibility: "published", folder: "Demo content/Plan types", group: "Plan type examples" },
      {
        key: "untouched-document", author: "hampton", type: "Design Doc", title: "Workspace invitations: first draft",
        tags: %w[collaboration demo], visibility: "published", folder: "Demo scenarios",
        scenario: "One version, no edits, no comments, no reviewers"
      },
      {
        key: "many-small-edits", author: "hampton", type: "Design Doc", title: "Workspace invitations: seven small improvements",
        tags: %w[collaboration demo], visibility: "published", folder: "Demo scenarios",
        scenario: "Eight versions with small attributed diffs. Open History and choose v1 in From and v8 in To."
      },
      {
        key: "pending-review", author: "hampton", type: "Design Doc", title: "Workspace invitations: awaiting approval",
        tags: %w[collaboration demo], visibility: "published", folder: "Demo scenarios",
        scenario: "Alex and Noura have pending approvals"
      },
      {
        key: "review-reassignment", author: "hampton", type: "Design Doc", title: "Workspace invitations: review history after reassignment",
        tags: %w[collaboration demo], visibility: "published", folder: "Demo scenarios", fixture: "approved-review",
        scenario: "Alex is Pending after reassignment; his earlier approval and removal remain in activity. Noura stays Approved"
      },
      {
        key: "changed-review", author: "hampton", type: "Design Doc", title: "Workspace invitations: review dismissed after edits",
        tags: %w[collaboration demo], visibility: "published", folder: "Demo scenarios",
        scenario: "Earlier v1 approvals remain history; v2 requires fresh review"
      },
      {
        key: "retained-review", author: "hampton", type: "Design Doc", title: "Workspace invitations: reviews retained after edits",
        tags: %w[collaboration demo], visibility: "published", folder: "Demo scenarios",
        scenario: "Automatic resets off; v1 reviews stay completed after v2 edits"
      },
      {
        key: "approved-review", author: "hampton", type: "Design Doc", title: "Workspace invitations: approved rollout",
        tags: %w[collaboration demo], visibility: "published", folder: "Demo scenarios",
        scenario: "Both approvers have approved; no pending approvals"
      },
      {
        key: "one-line-decision", author: "alex", type: "ADR", title: "Use UUIDv7 identifiers",
        tags: %w[architecture database], visibility: "published", folder: "Engineering/Architecture decisions"
      },
      {
        key: "api-gateway", author: "alex", type: "RFC", title: "RFC: Consolidating edge authentication in the API gateway",
        tags: %w[api security infrastructure], visibility: "published", folder: "Engineering/Active projects", fixture: :flowchart
      },
      {
        key: "mobile-checkout", author: "mateo", type: "Design Doc", title: "Mobile checkout: resilient state transitions when the network disappears",
        tags: %w[mobile reliability payments], visibility: "published", folder: "Product/Mobile", fixture: :state_diagram
      },
      {
        key: "spanish-brief", author: "mateo", type: "Product Brief", title: "Mejoras para la experiencia de incorporación",
        tags: %w[onboarding product localization], visibility: "published", folder: "Product/Discovery", fixture: :spanish
      },
      {
        key: "japanese-roadmap", author: "aiko", type: "Roadmap", title: "信頼性向上ロードマップ — 2027年前半",
        tags: %w[reliability roadmap], visibility: "published", folder: "Operations/Reliability", fixture: :japanese
      },
      {
        key: "arabic-research", author: "noura", type: "Research Note", title: "بحث: تقليل مخاطر سرقة الجلسات",
        tags: %w[security research authentication], visibility: "published", folder: "Research/Security", fixture: :arabic
      },
      {
        key: "incident-runbook", author: "aiko", type: "Runbook", title: "Payments API latency incident runbook",
        tags: %w[operations payments on-call], visibility: "published", folder: "Operations/Runbooks"
      },
      {
        key: "experiment-results", author: "sam", type: "Research Note", title: "Search ranking experiment #42",
        tags: %w[search experimentation data], visibility: "published", folder: "Research/Experiments", fixture: :table
      },
      {
        key: "draft-notes", author: "hampton", type: "General", title: PRIVATE_RETITLED_DOCUMENT_FROM,
        tags: %w[product draft], visibility: "draft", folder: "Personal notes",
        showcase: "Private document; its original title URL redirects after a retitle"
      },
      {
        key: "archived-proposal", author: "alex", type: "RFC", title: "Retired proposal: weekly XML exports",
        tags: %w[archive integrations], visibility: "published", archived: true, folder: "Engineering/Archive"
      },
      {
        key: "emoji-title", author: "hampton", type: "Product Brief", title: "Faster feedback loops ⚡",
        tags: %w[collaboration product], visibility: "published", folder: "Product/Discovery"
      },
      {
        key: "long-title", author: "noura", type: "Design Doc",
        title: "Designing a privacy-preserving audit trail for delegated administrative actions across regional data boundaries",
        tags: %w[security privacy compliance], visibility: "published", folder: "Engineering/Architecture decisions", fixture: :sequence_diagram
      },
      {
        key: "long-mobile-toc", author: "hampton", type: "Product Brief", title: "The complete guide to launching shared workspaces across web, iOS, and Android",
        tags: %w[collaboration mobile launch], visibility: "published", folder: "Product/Launches/Shared workspace"
      },
      {
        key: "code-walkthrough", author: "sam", type: "Design Doc", title: "Order discount engine: implementation walkthrough",
        tags: %w[pricing api design], visibility: "published", folder: "Engineering/Active projects", fixture: :code_walkthrough
      },
      {
        key: "collab-showcase", author: "hampton", type: "Design Doc", title: "Search latency: cutting p95 with a two-tier cache",
        tags: %w[search performance caching], visibility: "published", folder: "Engineering/Active projects", fixture: :collab_showcase
      },
      {
        key: "launch-deck", author: "hampton", type: "Presentation", title: "Shared workspaces launch — readout deck",
        tags: %w[collaboration launch], visibility: "published", folder: "Product/Launches/Shared workspace", fixture: :slideshow_deck
      },
      {
        key: "pattern-showcase", author: "sam", type: "Presentation", title: "Slide layout patterns — a tour of the deck design system",
        tags: %w[design slides], visibility: "published", folder: "Engineering/Active projects", fixture: :pattern_showcase
      },
      # A folder whose documents all repeat its name — the shape that makes
      # a real library unreadable, and exactly what URL slugs strip. These
      # land at /<handle>/liveorder/{cart-state-machine,…}, with
      # "LiveOrder" appearing once, in the folder segment where it belongs.
      {
        key: "liveorder-cart", author: "sam", type: "Design Doc", title: "LiveOrder cart state machine",
        tags: %w[orders design], visibility: "published", folder: RENAMED_FOLDER_TO
      },
      {
        key: "liveorder-webhooks", author: "sam", type: "Design Doc", title: "LiveOrder fulfillment webhooks",
        tags: %w[orders api], visibility: "published", folder: RENAMED_FOLDER_TO
      },
      # Collides with liveorder-pricing once that one is retitled: both
      # strip to `pricing-rules`, so one picks up a ~suffix.
      {
        key: "pricing-rules", author: "sam", type: "General", title: "Pricing rules",
        tags: %w[orders pricing], visibility: "published", folder: RENAMED_FOLDER_TO
      },
      {
        key: "liveorder-pricing", author: "sam", type: "General", title: RETITLED_DOCUMENT_FROM,
        tags: %w[orders pricing], visibility: "published", folder: RENAMED_FOLDER_TO
      },
      # No `folder:` — these sit loose at the root of Alex's library until
      # the agent organize run files them (AGENT_ORGANIZED_KEYS). Root-level
      # documents are also what /<handle> shows with no folder segment.
      {
        key: "agent-pick-metrics", author: "alex", type: "Research Note", title: "Activation metrics worth arguing about",
        tags: %w[product data], visibility: "published"
      },
      {
        key: "agent-pick-postmortem", author: "alex", type: "Runbook", title: "Postmortem: the Tuesday cache stampede",
        tags: %w[operations reliability], visibility: "published"
      },
      {
        key: "agent-pick-vendors", author: "alex", type: "General", title: "Vendor evaluation notes",
        tags: %w[procurement], visibility: "published"
      }
    ].freeze

    # Identity the collaboration fixtures attribute agent activity to —
    # renders as "Claude (via <user>)" in history, comments, and audit events.
    AGENT_NAME = "Claude"
    AGENT_TOKEN_NAME = "Claude Code (development seed)"
    AGENT_ORGANIZE_RUN_ID = "development-seed-organize-run"

    REVIEW_SCENARIOS = {
      "pending-review" => false,
      "approved-review" => true,
      "changed-review" => true,
      "retained-review" => true
    }.freeze

    SMALL_EDITS = [
      [ "a 500 ms timeout", "a 250 ms timeout", "Tighten the request timeout" ],
      [ "retry twice", "retry once", "Bound duplicate work during an outage" ],
      [ "retain receipts for 7 days", "retain receipts for 30 days", "Align receipt retention with support needs" ],
      [ "sample 1% of requests", "sample 5% of requests", "Increase the dark-read sample" ],
      [ "ramp to 10%", "ramp to 20%", "Expand the first rollout cohort" ],
      [ "alert above 2% errors", "alert above 1% errors", nil ],
      [ "review every month", "review every week", "Schedule weekly rollout checks" ]
    ].freeze

    def call(base_url: ENV.fetch("COPLAN_DEMO_BASE_URL", "http://localhost:3000"), performance: false)
      raise "Demo data is only available in development and test environments." unless Rails.env.local?

      base_url = base_url.delete_suffix("/")
      uri = URI.parse(base_url)
      raise ArgumentError, "Demo base URL must be an http(s) URL without a query or fragment" unless %w[http https].include?(uri.scheme) && uri.host && !uri.query && !uri.fragment

      puts "Seeding reusable development data..."
      catalog = ActiveRecord::Base.transaction do
        Coplan::Engine.load_seed
        users = seed_users
        plan_types = seed_plan_types
        # Before the documents: this rename has to land on an empty folder,
        # or seed_documents would create RENAMED_FOLDER_TO first and the
        # rename would collide with it.
        seed_renamed_folder(users)
        definitions = DOCUMENTS + PERFORMANCE_DOCUMENTS.select do |definition|
          performance || find_seed_document(definition.fetch(:key), users.fetch("hampton"))
        end
        plans = seed_documents(users, plan_types, definitions: definitions, mount_path: uri.path)
        seed_favorites(users, plans)
        seed_bundled_images(plans)
        seed_retitled_document(plans)
        seed_folder_descriptions(users)
        seed_collaboration_showcase(users, plans, base_url: base_url)
        seed_agent_organization_run(users, plans)
        seed_small_edits(users, plans)
        seed_usage_week(users, plans.fetch("usage-week"))
        seed_writing_sources(users, plans)
        seed_writing_word_edit(users, plans)
        seed_moved_writing(users, plans)
        seed_reviews(users, plans)
        seed_review_requests(users, plans)
        seed_review_reassignment(users, plans)
        seed_agent_access(users)
        seed_agent_connections(users) if Coplan.configuration.agent_connection_enabled?
        seed_content_discussions(users, plans)
        seed_discussion_margins(users, plans)
        seed_nested_outline(users, plans)
        seed_reading_specimen(users, plans)
        seed_collapsed_discussions(users, plans)
        seed_comment_reactions(users, plans)
        seed_deleted_comments(users, plans)
        seed_reference_gallery(plans, base_url: base_url)
        catalog = seed_catalog(users, plans, plan_types, base_url: base_url, definitions: definitions)
        seed_writing_history(users, plans, catalog)
        catalog
      end

      puts "Done! #{User.count} users, #{Plan.count} documents, #{Folder.count} folders, #{Tag.count} tags, " \
        "#{PlanType.count} document types, #{CommentThread.count} comment threads, " \
        "#{Reference.count} references, and #{LibraryEvent.count} library events."
      puts "Demo login: #{DEFAULT_EMAIL} (example host only; no password)."
      puts "Demo library: #{base_url}/#{catalog.url_path}"
    end

    def seed_users
      USERS.index_with do |attributes|
        email = "#{attributes.fetch(:key)}@example.com"
        external_id = "seed:#{attributes.fetch(:key)}"
        if User.where(email: email).where.not(external_id: external_id).exists?
          raise ArgumentError, "Demo login #{email} belongs to another identity. Use a dedicated development database."
        end
        user = User.find_by(external_id: external_id)
        # Upgrade the previous default demo identity in place. Keeping its
        # UUID preserves documents, version attribution, comments, and tokens.
        legacy_owner = attributes.fetch(:key) == "hampton" && user.nil? &&
          User.find_by(external_id: "seed:priya")
        user ||= legacy_owner || User.new(external_id: external_id)
        user.assign_attributes(
          external_id: external_id,
          name: attributes.fetch(:name),
          username: attributes.fetch(:key),
          email: email,
          title: attributes.fetch(:title),
          team: attributes.fetch(:team),
          admin: attributes.fetch(:admin, false),
          metadata: user.metadata.to_h.merge("development_seed" => true)
        )
        user.save!
        library = user.library
        library.update!(handle: "hampton") if legacy_owner && library.handle == "priya"
        user
      end.transform_keys { |attributes| attributes.fetch(:key) }
    end

    def seed_plan_types
      PlanTypes::InstallDefaults.call
      DEMO_TYPE_TO_DEFAULT.each do |legacy_name, shipped_name|
        next if legacy_name == shipped_name

        legacy_type = PlanType.find_by_name(legacy_name)
        next unless legacy_type && legacy_seed_type?(legacy_type) && !legacy_type.retired_from_creation?

        legacy_type.update!(metadata: legacy_type.metadata.to_h.merge("retired_from_creation" => true))
      end
      DEMO_TYPE_TO_DEFAULT.transform_values { |name| PlanType.find_by_name(name) }
    end

    def legacy_seed_type?(type)
      return true if type.metadata.to_h["development_seed"] == true

      # The original seed had no type marker. Only infer ownership when all
      # documents using it are known fixtures with their expected demo owner.
      plans = type.plans.includes(:created_by_user).to_a
      definitions = DOCUMENTS.index_by { |definition| definition.fetch(:key) }
      plans.any? && plans.all? do |plan|
        definition = definitions[plan.metadata.to_h["development_seed_key"]]
        definition && plan.created_by_user.external_id == "seed:#{definition.fetch(:author)}"
      end
    end

    def seed_documents(users, plan_types, mount_path:, definitions: DOCUMENTS)
      definitions.index_with do |definition|
        author = users.fetch(definition.fetch(:author))
        plan = find_seed_document(definition.fetch(:key), author)
        created = plan.nil?

        unless plan
          content = document_content(definition, mount_path: mount_path)
          origin = definition.fetch(:writing_source, "ai")
          token = seed_agent_token(author) if origin == "ai"
          input_sources = case origin
          when "human" then { "runs" => [ [ content.encode(Encoding::UTF_16LE).bytesize / 2, "human" ] ] }
          when "mixed"
            boundary = content.index("## Imported context")
            { "runs" => [ [ content[0...boundary].encode(Encoding::UTF_16LE).bytesize / 2, "human" ],
              [ content[boundary..].encode(Encoding::UTF_16LE).bytesize / 2, "unknown" ] ] }
          end
          plan = Plans::Create.call(
            title: definition.fetch(:title),
            content: content, input_sources: input_sources,
            actor_type: origin == "ai" ? "local_agent" : "human", agent_name: token&.agent_name, api_token_id: token&.id,
            user: author,
            plan_type_id: plan_types.fetch(definition.fetch(:type)).id,
            visibility: definition.fetch(:visibility)
          )
          plan.update!(
            archived_at: definition[:archived] ? Time.current : nil,
            metadata: plan.metadata.to_h.merge("development_seed_key" => definition.fetch(:key))
          )
        end

        # Older development seeds used their own overlapping type catalog.
        # Bring only seed-owned plans onto the shipped types; leave anything
        # a developer created or retitled alone.
        shipped_type = plan_types.fetch(definition.fetch(:type))
        plan.update!(plan_type: shipped_type) if plan.plan_type_id != shipped_type.id

        plan.tag_names = definition.fetch(:tags)
        # A definition with no folder stays at the library root — either
        # because that's the point (root-level documents) or because
        # something later files it (the agent organize run).
        place(plan, definition[:folder], author) if definition[:folder]
        seed_retitled_private_document(plan) if created && definition[:key] == "draft-notes"
        seed_performance_discussions({ definition[:key] => plan }) if created && definition[:performance_size]
        plan
      end.transform_keys { |definition| definition.fetch(:key) }
    end

    def find_seed_document(key, author)
      author.created_plans.detect { |plan| plan.metadata.to_h["development_seed_key"] == key }
    end

    def place(plan, path, user)
      folder = Folder.find_or_create_by_path!(path, library: user.library, created_by_user: user)
      result = Plans::Place.call(plan: plan, folder: folder, actor: user)
      raise result.error unless result.success?
    end

    # Renaming is where readable URLs earn their keep: the old address
    # keeps resolving. One folder rename leaves a prefix alias covering
    # every document under it, so /<handle>/order-platform/... still
    # lands after the folder became "LiveOrder".
    def seed_renamed_folder(users)
      author = users.fetch("sam")
      return if UrlAlias.exists?(path: "#{author.library.handle}/#{Slug.call(RENAMED_FOLDER_FROM)}")

      folder = Folder.find_or_create_by_path!(RENAMED_FOLDER_FROM,
        library: author.library, created_by_user: author)
      folder.update!(name: RENAMED_FOLDER_TO)
    end

    # A retitle leaves an exact alias behind, so a document shared under
    # its old name stays reachable — and this particular retitle makes the
    # slug collide with a sibling, which is what puts a ~suffix on one of
    # them. Skipped once the title has already moved.
    def seed_retitled_document(plans)
      document = plans.fetch("liveorder-pricing")
      return unless document.title == RETITLED_DOCUMENT_FROM

      retitle_document(document, RETITLED_DOCUMENT_TO)
    end

    def seed_retitled_private_document(document)
      return unless document.title == PRIVATE_RETITLED_DOCUMENT_FROM && document.draft? && !document.archived?

      retitle_document(document, PRIVATE_RETITLED_DOCUMENT_TO)
    end

    def retitle_document(document, title)
      Plans::ReplaceContent.call(plan: document,
        new_content: MarkdownDocumentTitle.normalize(document.current_content, fallback: title, override: true),
        base_revision: document.current_revision, actor_type: "system", actor_id: nil,
        change_summary: "Demonstrate a document rename")
    end

    # Folder descriptions give agents (and readers) semantics a bare name
    # can't carry — surfaced by the library map API and the workspace UI.
    FOLDER_DESCRIPTIONS = [
      { user: "hampton", path: "Engineering/Active projects", description: "Designs in flight this quarter — one document per project, review comments welcome." },
      { user: "sam", path: "Engineering/Active projects", description: "Implementation walkthroughs for systems Sam owns." },
      { user: "alex", path: "Engineering/Architecture decisions", description: "Durable ADRs — append-only; supersede rather than edit." },
      { user: "alex", path: "Reading list/Agent picks", description: "Cross-library picks filed by an agent organize run — worth a read this week." }
    ].freeze

    def seed_folder_descriptions(users)
      FOLDER_DESCRIPTIONS.each do |entry|
        user = users.fetch(entry.fetch(:user))
        folder = Folder.find_or_create_by_path!(entry.fetch(:path), library: user.library, created_by_user: user)
        folder.update!(description: entry.fetch(:description))
      end
    end

    # Everything an agent leaves behind, on one document: an attributed
    # version ("Claude (via …)" in history with token provenance), an agent
    # review comment, citation back matter, and comment threads in every
    # state a reviewer will meet — open, resolved, overlapping
    # anchors, and a general thread with no anchor at all.
    def seed_collaboration_showcase(users, plans, base_url:)
      plan = plans.fetch("collab-showcase")
      author = users.fetch("hampton")
      token = seed_agent_token(author)

      seed_agent_edit(plan, author, token, related_plan: plans.fetch("code-walkthrough"), base_url: base_url)
      seed_explicit_reference(plan)
      seed_comment_threads(users, plans, token)
    end

    # Named settings scenario: durable bootstrap, host-minted and child sessions,
    # missing identity, and enough history to exercise pagination. Never reset
    # a session someone has revoked or extend its lifetime on a later seed.
    def seed_agent_access(users)
      user = users.fetch("hampton")
      personal = seed_access_token(user, "Demo: Work laptop")
      seed_access_token(user, "Demo: Design review", parent_id: personal.id,
        agent_name: "Claude", expires_at: 7.days.from_now, last_used_at: 10.minutes.ago,
        metadata: { "harness" => "claude-code", "harness_version" => "demo", "model" => "Demo model" })
      seed_access_token(user, "Demo: Architecture research", agent_name: "Amp",
        expires_at: 2.days.from_now, last_used_at: 1.hour.ago,
        metadata: { "harness" => "amp", "model" => "Demo model" })
      seed_access_token(user, "Demo: Identity not reported", expires_at: 1.day.from_now)
      28.times do |i|
        seed_access_token(user, "Demo: Past session #{i + 1}", agent_name: "Claude",
          expires_at: (i + 1).days.ago, created_at: (i + 8).days.ago,
          revoked_at: (i.even? ? (i + 2).days.ago : nil),
          metadata: { "harness" => "claude-code" })
      end
    end

    CONNECTION_DEMOS = {
      "C0DEC-0FFEE" => [ "Demo: Browser approval", "pending" ],
      "DEAD0-BEEF0" => [ "Demo: Expired connection", "pending" ],
      "DEC11-0ED00" => [ "Demo: Declined connection", "denied" ]
    }.freeze

    def seed_agent_connections(users)
      CONNECTION_DEMOS.each do |code, (name, status)|
        digest = AgentConnectionRequest.digest(AgentConnectionRequest.normalize_code(code))
        next if AgentConnectionRequest.exists?(user_code_digest: digest)
        AgentConnectionRequest.create!(name: name, status: status,
          user: (users.fetch("hampton") if status == "denied"),
          user_code_digest: digest,
          # The redemption secret is discarded. Demo approval can never
          # hand a credential to anyone; use the helper for a real tryout.
          device_code_digest: AgentConnectionRequest.digest(SecureRandom.hex(32)),
          expires_at: code == "DEAD0-BEEF0" ? 1.minute.ago : 10.minutes.from_now)
      end
    end

    def seed_access_token(user, name, **attributes)
      ApiToken.find_by(user_id: user.id, name: name) ||
        ApiToken.create_with_raw_token(user: user, name: name, **attributes).first
    end

    def seed_agent_token(user)
      existing = ApiToken.find_by(user_id: user.id, name: AGENT_TOKEN_NAME)
      return existing if existing

      token, _raw = ApiToken.create_with_raw_token(
        user_id: user.id,
        name: AGENT_TOKEN_NAME,
        agent_name: AGENT_NAME,
        metadata: { "harness" => "claude-code", "development_seed" => true }
      )
      token
    end

    def seed_agent_edit(plan, author, token, related_plan:, base_url:)
      # Add one agent edit to the pristine fixture. Initial demo text also
      # has agent attribution; later local edits are the user's business.
      return unless plan.current_revision == 1

      content = plan.current_content
      updated = content.sub(
        "Facet counts may lag content by at most one minute.",
        "Facet counts may lag content by at most one minute — measured, not aspirational: the dark-read comparison in [§4](#section-4) enforces it."
      )
      # Root-mounted examples use readable URLs, which survive moves via
      # aliases. The reference resolver also recognizes mounted UUID routes;
      # use that form for a nested engine.
      related_path = if URI.parse(base_url).path.present?
        "plans/#{related_plan.id}"
      else
        related_plan.url_path.presence || "plans/#{related_plan.id}"
      end
      related_url = "#{base_url}/#{related_path}"
      updated = "#{updated.rstrip}\n\n## 5. Related reading\n\n- [#{related_plan.title}](#{related_url}) — the walkthrough whose ledger spot-check pattern [§4](#section-4) reuses.\n"
      return if updated == content

      Plans::ReplaceContent.call(
        plan: plan,
        new_content: updated,
        base_revision: plan.current_revision,
        actor_type: "local_agent",
        actor_id: author.id,
        agent_name: token.agent_name,
        api_token_id: token.id,
        change_summary: "Tie the freshness bound to the dark-read check and add related reading"
      )
    end

    # Links in prose are auto-extracted; an explicit reference is for a
    # resource that matters but is never linked — here, the Redis repo.
    def seed_explicit_reference(plan)
      reference = plan.references.find_or_initialize_by(url: "https://github.com/redis/redis")
      return if reference.persisted?

      reference.assign_attributes(key: "redis", title: "redis/redis", reference_type: "repository", source: "explicit")
      reference.save!
    end

    def seed_comment_threads(users, plans, token)
      showcase = plans.fetch("collab-showcase")
      hampton = users.fetch("hampton")

      # Open, anchored to prose.
      seed_thread(
        plan: showcase, user: users.fetch("sam"),
        anchor: "request-local memo",
        body: "Does the memo live on the request object or in a middleware-scoped store? If it's middleware, watch out for streamed responses holding it alive."
      )

      # An agent's review remark — renders as "Claude (via Hampton)".
      seed_thread(
        plan: showcase, user: hampton,
        anchor: "at most one minute",
        author_type: "local_agent", agent_name: token.agent_name, api_token: token,
        body: "[§3](#section-3) states the freshness bound but nothing cites where one minute comes from — the merchandising SLA pins it at 45 s. Worth reconciling before ramp."
      )

      # Raised, answered, resolved.
      seed_thread(
        plan: showcase, user: users.fetch("alex"),
        anchor: "allkeys-lru",
        resolved_by: hampton,
        body: "volatile-lru bit us on the sessions cluster — allkeys is the right call here since nothing sets TTLs."
      )

      # Overlapping anchors: an open thread nested inside a resolved one.
      seed_thread(
        plan: showcase, user: users.fetch("aiko"),
        anchor: "comparing them with cached results in the background",
        resolved_by: hampton,
        body: "Is the comparison sampled or total? Total doubles ranking load for the whole dark-read window."
      )
      seed_thread(
        plan: showcase, user: users.fetch("noura"),
        anchor: "cached results in the background",
        body: "The comparison writes through to the shared tier, right? Otherwise the dark-read never warms it and the ramp threshold lies."
      )

      # Still open — nobody's resolved it yet.
      seed_thread(
        plan: showcase, user: users.fetch("mateo"),
        anchor: "no per-key TTL tuning",
        body: "Add one sentence on what happens when the version-stamp publish itself fails — that's the first question ops will ask."
      )

      # A general remark with no anchor at all.
      seed_thread(
        plan: showcase, user: users.fetch("mateo"),
        body: "Strong direction. The dark-read bar (1 in 10,000) matches what mobile checkout used for its state-machine cutover — reusing that tooling should make the rollout cheap."
      )

      # Commenting works on documents dense with code, too.
      seed_thread(
        plan: plans.fetch("code-walkthrough"), user: users.fetch("aiko"),
        anchor: "Should MAX_STACK be a merchant setting instead of a constant?",
        body: "Coffee chains stack loyalty + happy hour + volume today — three is the observed max, so promoting this to a setting can wait for a real merchant ask."
      )
    end

    def seed_discussion_margins(users, plans)
      plan = plans.fetch("discussion-margins")
      [
        [ "alex", "receipt", "Which receipt identifies a retry?" ],
        [ "noura", "delivery", "Can delivery expose a previous tenant's address?" ],
        [ "sam", "retry", "What limits retry attempts?" ],
        [ "aiko", "timeout", "Which timeout should the on-call monitor?" ],
        [ "mateo", "rollback", "Can mobile clients tolerate rollback?" ],
        [ "alex", "first slide discussion", "Keep the first-slide marker with this slide." ],
        [ "noura", "second slide discussion", "Scroll this slide and watch the marker follow its text." ]
      ].each do |user, anchor, body|
        thread = seed_thread(plan: plan, user: users.fetch(user), anchor: anchor, body: body)
        # Only populate replies on initial creation; later edits and deletions are preserved.
        next unless thread && anchor == "receipt"

        thread.comments.create!(author_type: "human", author_id: users.fetch("hampton").id,
          body_markdown: "The request key identifies the receipt across retries.")
        thread.comments.create!(author_type: "human", author_id: users.fetch("noura").id,
          body_markdown: "Include the tenant in that key so the boundary stays explicit.")
      end
      seed_thread(plan: plan, user: users.fetch("sam"), anchor: "resolved example",
        body: "The retention period is now documented.", resolved_by: users.fetch("hampton"))
    end

    # Open discussions inside sub-sections, so a folded parent shows their
    # total in the outline.
    def seed_nested_outline(users, plans)
      plan = plans.fetch("nested-outline")
      [
        [ "sam", "idempotency key scoped to the cart", "Is the key generated by the client or the API? A client key survives an app restart mid-checkout." ],
        [ "aiko", "Keys expire after twenty-four hours", "Which client has the longest retry window today? Worth naming it here." ],
        [ "mateo", "older than thirty minutes", "Mobile checkout can sit on the payment sheet longer than that. Can we extend while the sheet is open?" ],
        [ "noura", "a reason for every order change", "Where are these reasons retained, and who can read them?" ]
      ].each { |user, anchor, body| seed_thread(plan: plan, user: users.fetch(user), anchor: anchor, body: body) }
    end

    def seed_thread(plan:, user:, body:, anchor: nil, source_token: nil, author_type: "human",
      agent_name: nil, api_token: nil, resolved_by: nil)
      return if seeded_thread?(plan, body)

      # Legacy seeds had no stored UUIDs. Match their author and anchor when
      # the original comment was already edited before this upgrade.
      candidates = plan.comment_threads.where(created_by_user_id: user.id)
      if source_token
        target = Plans::SourceTargets.verifier.verified(source_token, purpose: "comment")
        candidates = candidates.where(anchor_kind: target.fetch("kind"),
          anchor_start: target.fetch("start"), anchor_end: target.fetch("end"))
      else
        candidates = candidates.where(anchor_kind: nil, anchor_text: anchor)
      end
      if (existing = candidates.first)
        remember_seed_thread(plan, body, existing)
        return
      end

      thread = plan.comment_threads.new(
        plan_version: plan.current_plan_version,
        created_by_user: user,
        anchor_text: anchor,
        source_token: source_token,
        status: "open"
      )
      # Anchors resolve against current content; if a local edit removed the
      # anchored sentence, skip the fixture rather than fail the whole seed.
      unless thread.save
        warn "  Skipping seed comment (anchor no longer matches): #{anchor.inspect}"
        return
      end

      thread.comments.create!(
        body_markdown: body,
        author_type: author_type,
        author_id: user.id,
        agent_name: agent_name,
        api_token_id: api_token&.id
      )
      thread.resolve!(resolved_by) if resolved_by
      remember_seed_thread(plan, body, thread)
      thread
    end

    def seeded_thread?(plan, body)
      key = Digest::SHA256.hexdigest(body)
      ids = plan.metadata.to_h.fetch("development_seed_threads", {})
      return true if ids[key] && plan.comment_threads.exists?(id: ids[key])

      # Upgrade older fixtures once, then identify them by thread UUID even
      # after a person edits or deletes the original comment.
      comment = Comment.where(comment_thread_id: plan.comment_threads.select(:id))
        .find_by(body_markdown: body)
      return false unless comment

      remember_seed_thread(plan, body, comment.comment_thread)
      true
    end

    def remember_seed_thread(plan, body, thread)
      ids = plan.metadata.to_h.fetch("development_seed_threads", {})
      plan.update!(metadata: plan.metadata.to_h.merge("development_seed_threads" =>
        ids.merge(Digest::SHA256.hexdigest(body) => thread.id)))
    end

    # A bulk organize run attributed to an agent: three of Alex's loose
    # documents swept into a folder, every audit event carrying the agent
    # name, token provenance, and a shared run_id (visible via ?run_id= on
    # the API). The documents start unfiled — DOCUMENTS gives them no
    # folder — so the run is what puts them somewhere, and a re-seed finds
    # them already there and logs nothing new.
    def seed_agent_organization_run(users, plans)
      curator = users.fetch("alex")
      token = seed_agent_token(curator)
      folder = Folder.find_or_create_by_path!("Reading list/Agent picks", library: curator.library, created_by_user: curator)

      AGENT_ORGANIZED_KEYS.each do |key|
        result = Plans::Place.call(
          plan: plans.fetch(key),
          folder: folder,
          actor: curator,
          actor_type: "local_agent",
          agent_name: token.agent_name,
          api_token_id: token.id,
          run_id: AGENT_ORGANIZE_RUN_ID,
          event_metadata: { "source" => "development_seed" }
        )
        raise result.error unless result.success?
      end
    end

    def document_content(definition, mount_path: "")
      return PerformanceDocument.source(definition[:performance_size]) if definition[:performance_size]

      key = definition[:fixture] || definition.fetch(:key)
      content = File.read(File.join(CONTENT_ROOT, "#{key}.md"))
      content = content.gsub("{{demo_mount_path}}") { mount_path }
      content = content.gsub("{{demo_logo_url}}") { demo_logo_url }
      content = "# #{definition.fetch(:title)}\n\n#{content}"
      if %i[slideshow_deck pattern_showcase].include?(definition[:fixture])
        "# #{definition.fetch(:title)}\n\n::: {.presentation}\n\n#{content}\n\n:::"
      else
        content
      end
    end

    def seed_performance_discussions(plans)
      PERFORMANCE_DOCUMENTS.each do |definition|
        plan = plans[definition[:key]]
        next unless plan && plan.current_revision == 1 && plan.comment_threads.empty?

        PerformanceDocument::ANCHORS.each do |quote|
          thread = plan.comment_threads.create!(plan_version: plan.current_plan_version,
            created_by_user: plan.created_by_user, anchor_text: quote, anchor_from_rendered_text: true)
          thread.comments.create!(author_type: "human", author_id: plan.created_by_user_id,
            body_markdown: "Keep this checkpoint attached to the same words after edits elsewhere in the document.")
        end
      end
    end

    def demo_logo_url
      ActionController::Base.helpers.asset_path("coplan/demo-logo.png")
    end

    def seed_bundled_images(plans)
      %w[mixed-slides formatting-gallery pattern-showcase].each do |key|
        plan = plans.fetch(key)
        content = document_content(DOCUMENTS.find { |entry| entry[:key] == key })
        legacy = content.gsub(demo_logo_url, "/coplan-logo.png")
        next unless content != legacy && plan.current_content == legacy

        Plans::ReplaceContent.call(plan: plan, new_content: content,
          base_revision: plan.current_revision, actor_type: "system", actor_id: plan.created_by_user_id,
          change_summary: "Use the engine's bundled demo image")
      end
    end

    # Import a dated review log once. Anchor its dates to the fixture's
    # creation so re-seeding never slides its history into a new window.
    def seed_usage_week(users, plan)
      return unless plan.current_revision == 1

      first = plan.current_plan_version
      start = first.created_at.utc - 6.days
      plan.update_columns(created_at: start)
      first.update_columns(created_at: start)
      hampton = users.fetch("hampton")
      claude = seed_agent_token(hampton)
      codex = seed_access_token(hampton, "Usage demo – Codex", agent_name: "Codex", metadata: { "harness" => "codex" })
      [
        [ nil, "Invite the checkout reviewers." ],
        [ claude, "Draft the rollout checklist." ],
        [ codex, "Add the rollback steps." ],
        [ claude, "Document the first pilot review." ],
        [ nil, "Confirm who owns the next review." ],
        [ codex, "Summarize the pilot decisions." ]
      ].each_with_index do |(token, entry), i|
        content = "#{plan.current_content.rstrip}\n\n- #{entry}\n"
        edit = Plans::ReplaceContent.call(plan: plan, new_content: content, base_revision: plan.current_revision,
          change_summary: entry, actor_type: token ? "local_agent" : "human", actor_id: hampton.id,
          api_token_id: token&.id, agent_name: token&.agent_name)
        edit.fetch(:version).update_columns(created_at: start + (i + 1).days)
      end
      WritingProvenanceJob.perform_now(plan_id: plan.id, restart: true)
    end

    def seed_small_edits(users, plans)
      plan = plans.fetch("many-small-edits")
      # Only initialize history on an untouched fixture. Re-seeding never
      # injects changes into a document someone has started working on.
      return unless plan.current_revision == 1 && plan.current_content == document_content(DOCUMENTS.find { |d| d[:key] == "many-small-edits" })

      author = users.fetch("hampton")
      token = seed_agent_token(author)
      SMALL_EDITS.each do |before, after, summary|
        Plans::ReplaceContent.call(
          plan: plan, new_content: plan.current_content.sub(before, after),
          base_revision: plan.current_revision, actor_type: "local_agent",
          actor_id: author.id, agent_name: token.agent_name, api_token_id: token.id,
          change_summary: summary
        )
      end
    end

    # A fresh checkout includes one required and one optional task. Never
    # reset a response somebody recorded while trying the feature.
    def seed_review_reassignment(users, plans)
      plan = plans.fetch("review-reassignment")
      # Any existing assignment means this scenario has been initialized or tried.
      return if plan.review_requests.exists?

      old = Reviews::Request.call(plan: plan, reviewer: users.fetch("alex"), actor: plan.created_by_user)
      Reviews::Respond.call(request: old, actor: old.reviewer, revision: plan.current_revision,
        decision: "approved", note: "The invitation audit trail is clear.")
      Reviews::Remove.call(plan: plan, request_id: old.id, actor: plan.created_by_user)
      Reviews::Request.call(plan: plan, reviewer: old.reviewer, actor: plan.created_by_user, create_only: true)
      other = Reviews::Request.call(plan: plan, reviewer: users.fetch("noura"), actor: plan.created_by_user)
      Reviews::Respond.call(request: other, actor: other.reviewer, revision: plan.current_revision, decision: "approved")
    end

    def seed_review_requests(users, plans)
      plan = plans.fetch("collab-showcase")
      [ [ "alex", "required" ], [ "sam", "optional" ] ].each do |key, requirement|
        next if plan.review_requests.where(reviewer: users.fetch(key)).exists?
        Reviews::Request.call(plan: plan, reviewer: users.fetch(key), actor: plan.created_by_user, requirement: requirement)
      end
    end

    def seed_writing_sources(users, plans)
      plan = plans.fetch("writing-mixed")
      definition = DOCUMENTS.find { |item| item[:key] == "writing-mixed" }
      return unless plan.current_revision == 1 && plan.current_content == document_content(definition)
      token = seed_agent_token(users.fetch("hampton"))
      Plans::ReplaceContent.call(plan: plan, new_content: plan.current_content + "\n\n## Agent proposal\n\nRetry transient failures with exponential backoff. Retain event IDs so consumers can safely deduplicate deliveries.\n",
        base_revision: 1, actor_type: "local_agent", actor_id: users.fetch("hampton").id,
        agent_name: token.agent_name, api_token_id: token.id, change_summary: "Add the agent's retry proposal")
    end

    def seed_writing_word_edit(users, plans)
      plan = plans.fetch("writing-word-edit")
      content = document_content(DOCUMENTS.find { |item| item[:key] == "writing-word-edit" })
      return unless plan.current_revision == 1 && plan.current_content == content
      changed = content.sub("may retry", "may not retry")
      Plans::ReplaceContent.call(plan: plan, new_content: changed, base_revision: 1,
        actor_type: "human", actor_id: users.fetch("hampton").id, change_summary: "Change retry policy with one word",
        input_sources: { "runs" => [ [ changed.encode(Encoding::UTF_16LE).bytesize / 2, "human" ] ] })
    end

    def seed_moved_writing(users, plans)
      plan = plans.fetch("writing-moved")
      content = document_content(DOCUMENTS.find { |item| item[:key] == "writing-moved" })
      return unless plan.current_revision == 1 && plan.current_content == content
      title, sections = content.split("## Current Architecture", 2)
      moved, kept = ("## Current Architecture" + sections).split("## Proposal", 2)
      kept = "## Proposal" + kept
      [ [ title + kept, "Cut architecture before reordering" ], [ title + kept + "\n" + moved, "Paste architecture below the proposal" ] ].each do |text, summary|
        Plans::ReplaceContent.call(plan: plan, new_content: text, base_revision: plan.current_revision,
          actor_type: "human", actor_id: users.fetch("hampton").id, change_summary: summary,
          input_sources: { "runs" => [ [ text.encode(Encoding::UTF_16LE).bytesize / 2, "unknown" ] ] })
      end
    end

    # Demo fixture origin is explicit simulation data. Reconstruct only seed-owned
    # initial versions; never replace the input evidence from a person's later edit.
    def seed_writing_history(users, plans, catalog)
      definitions = DOCUMENTS.index_by { |item| item[:key] }
      plans.merge("demo-library" => catalog).each do |key, plan|
        first = plan.plan_versions.find_by!(revision: 1)
        origin = definitions[key]&.fetch(:writing_source, "ai") || "ai"
        existing = first.writing_provenance.to_h
        if origin == "legacy_unknown" && plan.writing_provenance_backfill.nil?
          first.update_columns(created_at: Time.utc(2026, 7, 9))
          plan.update_columns(writing_provenance_backfill: { "legacy_revision" => 1, "revision" => 0 })
          WritingProvenanceJob.perform_now(plan_id: plan.id, restart: true)
          next
        end
        if origin == "legacy" && plan.writing_provenance_backfill.nil?
          plan.update_columns(writing_provenance_backfill: { "legacy_revision" => 1, "revision" => 0 })
          WritingProvenanceJob.perform_now(plan_id: plan.id, restart: true)
          next
        end
        expected_kind = { "ai" => "ai", "unknown" => "unknown" }[origin]
        ready = existing.dig("write_source", "origin_revision") && (!expected_kind || existing.dig("summary", "counts", expected_kind) == existing.dig("summary", "total"))
        next if ready
        if origin == "ai"
          token = seed_agent_token(users.fetch("hampton"))
          first.writing_provenance = first.writing_provenance.to_h.merge("write_source" => {
            "kind" => "ai", "user_id" => first.actor_id, "agent_name" => token.agent_name,
            "harness" => "claude-code", "harness_name" => "Claude" })
          first.update_columns(writing_provenance: first.writing_provenance)
        elsif origin == "unknown"
          first.update_columns(writing_provenance: first.writing_provenance.to_h.merge("write_source" => { "kind" => "unknown", "user_id" => first.actor_id }))
        end
        WritingProvenanceJob.perform_now(plan_id: plan.id, restart: true)
      end
    end

    def seed_reviews(users, plans)
      REVIEW_SCENARIOS.each do |key, approved|
        plan = plans.fetch(key)
        plan.update!(reset_reviews_on_change: false) if key == "retained-review" && plan.current_revision == 1
        %w[alex noura].each do |reviewer|
          collaborator = plan.plan_collaborators.find_or_initialize_by(user: users.fetch(reviewer))
          unless collaborator.persisted?
            collaborator.assign_attributes(role: "approver", added_by_user: users.fetch("hampton"))
            collaborator.approved_at = Time.current if approved
            collaborator.save!
          end
          next if plan.review_requests.where(reviewer: users.fetch(reviewer)).exists?

          request = Reviews::Request.call(plan: plan, reviewer: users.fetch(reviewer), actor: plan.created_by_user)
          Reviews::Respond.call(request: request, actor: request.reviewer, revision: plan.current_revision, decision: "approved") if approved
        end
        if %w[changed-review retained-review].include?(key) && plan.current_revision == 1
          Plans::ReplaceContent.call(plan: plan, new_content: "#{plan.current_content}\n\nUpdated after approval: the retry policy has changed.\n",
            base_revision: 1, actor_type: "human", actor_id: plan.created_by_user_id)
        end
      end
    end

    def seed_content_discussions(users, plans)
      examples = plans.fetch("api-comment-anchors")
      {
        "Read the `response.deadline` field." => "Should clients display this deadline in the viewer's timezone?",
        "| Composer | Reads the `response.deadline` field. |" => "Can we document the response when this field is absent?",
        "No deadline means available." => "Does this policy also apply to older records?",
        "<!-- internal annotation -->" => "This source-only annotation is reachable from the document Comments section."
      }.each do |anchor, body|
        seed_thread(plan: examples, user: users.fetch("alex"), anchor: anchor, body: body)
      end

      selections = [
        [ "diagram-comments", "mermaid_node", "Queue[", "Node Queue", "Should this queue have a separate retry budget per workspace?" ],
        [ "diagram-comments", "mermaid_edge", "retry", "Connection Queue → Delivery", "What backoff do we use on this retry connection?" ],
        [ "entity-relationships", "mermaid_diagram", "erDiagram", "Entire diagram", "Does accepting an invitation create membership atomically with consuming it?" ],
        [ "class-model", "mermaid_diagram", "classDiagram", "Entire diagram", "Should both adapters expose the same delivery outcome codes?" ],
        [ "long-title", "mermaid_diagram", "sequenceDiagram", "Entire diagram", "Does the receipt response wait for the region-local audit write?" ],
        [ "mobile-checkout", "mermaid_diagram", "stateDiagram", "Entire diagram", "Where does an expired receipt transition after reconnecting?" ],
        [ "table-gallery", "table_cell", "queued", "Delivery status", "How long can this receipt remain queued before the admin sees a warning?" ],
        [ "reading-specimen", "mermaid_node", "Dead[", "Node Dead", "Who gets paged when a partner's events start dead-lettering?" ],
        [ "reading-specimen", "table_cell", "about 4.7 h", "Cumulative (worst case)", "The contract says 24 hours, but this schedule gives up after about five. Is that intentional?" ]
      ]
      selections.each do |key, kind, fragment, label, body|
        plan = plans.fetch(key)
        next if seeded_thread?(plan, body)

        content = plan.current_content
        range = Plans::SourceTargets.new(content).ranges.find do |target_kind, start, finish|
          target_kind == kind && content[start...finish].include?(fragment)
        end
        next unless range # Preserve locally edited examples whose target was removed.

        _, start, finish = range
        data = { "digest" => Digest::SHA256.hexdigest(content), "kind" => kind,
          "start" => start, "end" => finish, "label" => label }
        token = Plans::SourceTargets.verifier.generate(data, purpose: "comment")
        seed_thread(plan: plan, user: users.fetch("alex"), body: body, source_token: token)
      end
    end

    # The prose discussions a reader meets in a real review, so a visual
    # change to the document can be judged with its highlights in place.
    # Diagram and table-cell threads come from seed_content_discussions.
    def seed_reading_specimen(users, plans)
      plan = plans.fetch("reading-specimen")
      hampton = users.fetch("hampton")
      token = seed_agent_token(hampton)

      seed_thread(
        plan: plan, user: users.fetch("noura"),
        anchor: "Partners see the same payload, headers, and signature as today.",
        body: "Signatures include a timestamp. A retry six hours later carries a new one, so partners that reject stale timestamps will see the same event as \"new\". Can we say which timestamp a retry signs?"
      )

      # An open question an agent has already answered.
      question = seed_thread(
        plan: plan, user: users.fetch("alex"),
        anchor: "workers claim per partner with a concurrency cap",
        body: "Is 2 per partner enough for the two partners that send us 40% of volume? I'd expect a backlog during their evening peak."
      )
      question&.comments&.create!(
        body_markdown: "At their peak of 180 events/min and a p50 response of 300 ms, two workers clear about 400/min, so 2 keeps up. " \
          "It falls behind only when their p50 passes 650 ms. I'd keep 2 and alert on per-partner queue age above 5 minutes.",
        author_type: "local_agent", author_id: hampton.id, agent_name: token.agent_name, api_token_id: token.id
      )

      seed_thread(
        plan: plan, user: users.fetch("sam"),
        anchor: "Delivered rows are deleted after 7 days",
        resolved_by: hampton,
        body: "Support asks about deliveries up to 30 days back. Can we keep delivered rows for 30 days, or copy them to the audit log first?"
      )

      seed_thread(
        plan: plan, user: users.fetch("aiko"),
        body: "This reads well. Please link the dashboard we'll watch during each rollout step before the first partner is enabled."
      )
    end

    # Most discussions sit inside closed <details>, one of them nested, so
    # the summary badges, j/k, and deep links all have to open a section.
    def seed_collapsed_discussions(users, plans)
      plan = plans.fetch("collapsed-discussions")
      [
        [ "alex", "Caching the rules per cart", "Is the cache shared across checkout workers, or one per process?" ],
        [ "sam", "one discount rule query", "Can we confirm this with a trace from a 40-item cart?" ],
        [ "aiko", "filters item categories in memory", "Would an index on merchant and category make the cache unnecessary?" ],
        [ "noura", "Weekend traffic was excluded", "Were weekday campaign days excluded too?" ],
        [ "mateo", "Precomputing prices nightly", "Could we precompute only for merchants whose rules rarely change?" ]
      ].each do |user, anchor, body|
        seed_thread(plan: plan, user: users.fetch(user), anchor: anchor, body: body)
      end
      seed_thread(plan: plan, user: users.fetch("alex"), anchor: "halves the time",
        body: "What does batching do to the p99?", resolved_by: users.fetch("hampton"))
    end

    # Replies and reactions are added only when a thread is first created,
    # so re-seeding never restores a reaction someone removed.
    REACTION_DISCUSSIONS = [
      { user: "alex", anchor: "valid for seven days",
        body: "Seven days matches what support already tells people. Ship it.",
        reactions: { "thumbs_up" => %w[hampton sam mateo], "eyes" => %w[noura] },
        replies: [ { user: "sam", body: "Agreed. We can revisit if expired-link tickets go up.", reactions: { "heart" => %w[alex hampton] } } ] },
      { user: "noura", anchor: "revoked the invitation",
        body: "Check revocation right before sending, not when the reminder is scheduled.",
        reactions: { "rocket" => %w[aiko alex], "tada" => %w[mateo] } },
      { user: "hampton", anchor: "appear in the person's workspace switcher",
        body: "I lean yes, but I want a second opinion from someone on identity.",
        reactions: { "smile" => %w[alex] } }
    ].freeze

    def seed_favorites(users, plans)
      own_document = plans.fetch("table-gallery")
      return if own_document.metadata["development_favorites_seeded"]

      favorites = users.fetch("hampton").plan_favorites
      now = Time.current
      brief = plans.fetch("spanish-brief")
      [ brief, own_document ].each_with_index do |plan, index|
        favorites.find_or_create_by!(plan: plan) do |favorite|
          favorite.last_viewed_at = now - index.days
          favorite.last_viewed_revision = plan.current_revision
        end
      end
      if brief.current_revision == 1
        Plans::ReplaceContent.call(plan: brief, new_content: "#{brief.current_content.rstrip}\n\nIncluye un ejemplo para cada paso.\n",
          base_revision: brief.current_revision, actor_type: "human", actor_id: brief.created_by_user_id)
      end
      own_document.update!(metadata: own_document.metadata.merge("development_favorites_seeded" => true))
    end

    def seed_comment_reactions(users, plans)
      plan = plans.fetch("comment-reactions")
      REACTION_DISCUSSIONS.each do |discussion|
        thread = seed_thread(plan: plan, user: users.fetch(discussion[:user]), anchor: discussion[:anchor], body: discussion[:body])
        next unless thread

        add_seed_reactions(thread.comments.first, users, discussion[:reactions])
        discussion.fetch(:replies, []).each do |reply|
          comment = thread.comments.create!(body_markdown: reply[:body], author_type: "human", author_id: users.fetch(reply[:user]).id)
          add_seed_reactions(comment, users, reply[:reactions])
        end
      end
    end

    def seed_deleted_comments(users, plans)
      thread = seed_thread(plan: plans.fetch("deleted-comments"), user: users.fetch("hampton"),
        body: "Draft note retained for admin review.")
      return unless thread

      thread.comments.create!(author_type: "human", author_id: users.fetch("alex").id,
        body_markdown: "This reply keeps the discussion visible after the opening comment is deleted.")
      Comments::SoftDelete.call(comment: thread.comments.order(:created_at).first, actor: users.fetch("hampton"))
    end

    def add_seed_reactions(comment, users, reactions)
      reactions.each do |kind, keys|
        keys.each { |key| comment.reactions.create!(user: users.fetch(key), kind: kind) }
      end
    end

    def seed_reference_gallery(plans, base_url:)
      plan = plans.fetch("reference-gallery")
      definition = DOCUMENTS.find { |entry| entry[:key] == "reference-gallery" }
      return unless plan.current_content == document_content(definition)

      target = plans.fetch("diagram-comments")
      content = plan.current_content.sub("{{demo_document_url}}", "#{base_url}/plans/#{target.id}")
      Plans::ReplaceContent.call(plan: plan, new_content: content,
        base_revision: plan.current_revision, actor_type: "system", actor_id: plan.created_by_user_id,
        change_summary: "Link the reference gallery to the commentable flowchart")
      reference = plan.references.find_or_initialize_by(url: "https://github.com/rails/rails")
      reference.assign_attributes(source: "explicit", reference_type: "repository", key: "rails", title: "Rails repository")
      reference.save!
      References::ExtractFromContent.call(plan: plan)
    end

    def connection_demo_links(base_url)
      return "" unless Coplan.configuration.agent_connection_enabled?
      prefix = URI.parse(base_url).path
      <<~MARKDOWN
        The **agent-connection** scenario previews browser approval. These requests
        have no redeemable secret; run the helper from [Agent setup](#{prefix}/_/agent/setup)
        to try a real local connection. Re-seeding preserves decisions and expiry.

        - [Pending approval](#{prefix}/_/agent/connect?user_code=C0DEC-0FFEE) — match code `C0DEC-0FFEE`.
        - [Expired request](#{prefix}/_/agent/connect?user_code=DEAD0-BEEF0).
        - [Declined request](#{prefix}/_/agent/connect?user_code=DEC11-0ED00).
      MARKDOWN
    end

    def seed_catalog(users, plans, plan_types, base_url:, definitions: DOCUMENTS)
      author = users.fetch("hampton")
      existing = find_seed_document("demo-library", author)
      usage_plan = plans.fetch("usage-week")
      final_edit = usage_plan.plan_versions.where(revision: 7).pick(:created_at)
      usage_end = (final_edit || usage_plan.created_at).utc.to_date

      groups = definitions.group_by do |definition|
        if definition[:group]
          definition[:group]
        elsif %i[flowchart state_diagram sequence_diagram].include?(definition[:fixture])
          "Diagrams"
        elsif %i[table code_walkthrough].include?(definition[:fixture])
          "Tables and rich text"
        elsif definition[:fixture] == :collab_showcase
          "References"
        elsif definition[:scenario]
          "Review scenarios"
        elsif definition[:type] == "Presentation"
          "Presentations"
        elsif definition[:key].start_with?("liveorder-", "agent-pick-") || %w[draft-notes archived-proposal pricing-rules].include?(definition[:key])
          "Libraries and visibility"
        else
          "More documents"
        end
      end
      order = [ "Performance", "Diagrams", "Presentations", "Tables and rich text", "Discussions", "References", "Writing sources",
        "Plan type examples", "More documents", "Libraries and visibility", "Review scenarios" ]
      sections = order.filter_map do |heading|
        definitions = groups[heading]
        next unless definitions

        links = definitions.map do |definition|
          plan = plans.fetch(definition.fetch(:key))
          state = definition[:showcase] || definition[:scenario] || {
            flowchart: "Architecture flowchart; node and edge commenting",
            state_diagram: "State diagram; whole-diagram commenting",
            sequence_diagram: "Sequence diagram; whole-diagram commenting",
            slideshow_deck: "Multi-slide launch deck with speaker notes and tasks",
            pattern_showcase: "Slide layouts: title, columns, code, diagram, image, quote, and table"
          }[definition[:fixture]] || definition[:fixture]&.to_s&.tr("_", " ") || "Document and readable URLs"
          # Relative links stay in the browser's current host and avoid
          # duplicating the entire index in the extracted References list.
          path = "#{URI.parse(base_url).path}/#{plan.url_path}"
          title = plan.title.gsub(/[\\\[\]]/) { |character| "\\#{character}" }.gsub(/[\r\n]+/, " ")
          "- [#{title}](#{path}) — **#{plan.plan_type.name}**. #{state}. `#{definition.fetch(:key)}`"
        end
        "## #{heading}\n\n#{links.join("\n")}"
      end
      type_links = plans.values.group_by { |plan| plan.plan_type.name }.sort.map do |name, examples|
        plan = examples.find { |example| example.created_by_user_id == author.id } || examples.first
        path = "#{URI.parse(base_url).path}/#{plan.url_path}"
        "- **#{name}** — [open an example](#{path})"
      end
      content = <<~MARKDOWN
        # Demo library

        Sign in as **#{DEFAULT_EMAIL}** in the example host. Start with a content surface:
        diagrams, slides, tables, rich text, or references. Every link below names its
        actual plan type and what you can try. Hampton owns the focused content examples.

        Jump to [Diagrams](#diagrams), [Presentations](#presentations),
        [Tables and rich text](#tables-and-rich-text), [Discussions](#discussions),
        [References](#references), or [Every plan type](#every-plan-type).

        Flowcharts support node and connection comments. Other Mermaid types support
        whole-diagram comments. Browse first; press **C** or choose **Comment** when
        you want to comment. Diagrams and tables include seeded discussions to open.

        This is the shared demo and development library shipped with Coplan. Each key is
        a named scenario. Start here when trying a feature, taking screenshots, or
        extending the examples. Re-seeding adds missing documents and keeps local edits,
        approvals, and resolved discussions. Use a fresh database for the initial states.

        #{sections.join("\n\n")}

        ## Usage analytics

        [Explore usage analytics](#{URI.parse(base_url).path}/_/analytics?days=7&ending=#{usage_end.iso8601}) as Hampton.
        Compare edits by people and agents, inspect Claude and Codex in the editing tool
        breakdown, and select Plans created to explore the seeded document types.

        ## Favorites

        Open [Favorites](#{URI.parse(base_url).path}/_/favorites) from the workspace sidebar for the **cross-library-favorites** scenario.
        The list starts with Mateo's onboarding brief and Hampton's table gallery.
        Mateo's brief shows **Updated** until you open it. Open Search and type
        `incorporacion` with Favorites selected, or reopen a document to move it to the top.
        Use the star on a Favorites row to remove it, then choose Undo to restore it.

        ## Agent access

        [Open agent access settings](#{URI.parse(base_url).path}/_/settings) as Hampton.
        The **agent-access** scenario includes a personal token for a work laptop,
        child and host-authenticated sessions, missing identity, and paginated history.
        Search by agent or harness, inspect session details, or revoke access.
        Re-seeding preserves revocations and expiry dates.
        #{connection_demo_links(base_url)}

        ## A small detour

        [Open the missing-page puzzle](#{URI.parse(base_url).path}/_/not-found).
        The **missing-page** scenario returns a real 404 with navigation and a
        tile-rotation puzzle behind the puzzle-piece icon below the glass panel. Connect IN to OUT using clicks, taps, or arrow keys
        and Enter. Start over resets the puzzle; re-seeding leaves it available.

        ## Every plan type

        These are the twelve types shipped with the engine, each with a real document.
        The document type is separate from the content it contains: a design can include
        a diagram, and a presentation can mix prose with decks.

        #{type_links.join("\n")}

        ## Contributing an example

        Add a Markdown file to `engine/db/demo/content`, a definition to `DOCUMENTS` in
        `engine/lib/coplan/development_seed.rb`, and a behavioral assertion to
        `spec/lib/development_seed_spec.rb`. Run `bin/rails coplan:demo:seed`.
      MARKDOWN
      if existing
        # Refresh an untouched generated index as the library grows. A local
        # edit to the index is preserved just like any other demo document.
        return existing unless existing.current_plan_version.content_sha256 == existing.metadata["development_catalog_sha"]

        Plans::ReplaceContent.call(plan: existing, new_content: content,
          base_revision: existing.current_revision, actor_type: "local_agent", actor_id: author.id,
          agent_name: seed_agent_token(author).agent_name, api_token_id: seed_agent_token(author).id,
          change_summary: "Refresh the demo library index")
        existing.update!(metadata: existing.metadata.merge("development_catalog_sha" => existing.current_plan_version.content_sha256))
        return existing
      end

      plan = Plans::Create.call(title: "Demo library", content: content, user: author,
        actor_type: "local_agent", agent_name: seed_agent_token(author).agent_name, api_token_id: seed_agent_token(author).id,
        plan_type_id: plan_types.fetch("General").id, visibility: "published")
      plan.update!(metadata: plan.metadata.to_h.merge("development_seed_key" => "demo-library",
        "development_catalog_sha" => plan.current_plan_version.content_sha256))
      plan.tag_names = %w[demo examples]
      plan
    end
  end
end
