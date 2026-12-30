require "rails_helper"
require "coplan/development_seed"

RSpec.describe Coplan::DevelopmentSeed do
  describe ".call" do
    it "adds optional large documents and preserves edits and deleted discussions on reseed" do
      described_class.call(performance: true)
      described_class::PERFORMANCE_DOCUMENTS.each do |definition|
        plan = seeded_plan(definition.fetch(:key))
        target = Coplan::PerformanceDocument::SIZES.fetch(definition.fetch(:performance_size))
        expect(plan.current_content.bytesize).to be_within(2_000).of(target)
        expect(plan.current_content).to include("👩‍💻", "مرحبا", "const records = [", "| Montréal |")
        expect(plan.comment_threads.pluck(:anchor_text)).to match_array(Coplan::PerformanceDocument::ANCHORS)
        expect(plan.comment_threads.map(&:anchor_valid?)).to all(be(true))
        expect(seeded_plan("demo-library").current_content).to include(plan.url_path)
      end
      plan = seeded_plan("performance-100kb")
      plan.comment_threads.destroy_all
      Coplan::Plans::ReplaceContent.call(plan: plan, new_content: "#{plan.current_content}\nMy retained edit.\n",
        base_revision: plan.current_revision, actor_type: "human", actor_id: plan.created_by_user_id)
      revision = plan.reload.current_revision
      # A normal reseed also retains the optional examples and their index links.
      described_class.call
      expect(plan.reload.current_revision).to eq(revision)
      expect(plan.current_content).to end_with("My retained edit.\n")
      expect(plan.comment_threads).to be_empty
      expect(seeded_plan("demo-library").current_content).to include(plan.url_path)
      expect(Coplan::Plan.all.count { |item| item.metadata["development_seed_key"].to_s.start_with?("performance-") }).to eq(3)
    end

    it "seeds a week of human and agent edits and preserves its timeline on re-seed" do
      described_class.call
      plan = seeded_plan("usage-week")
      history = plan.plan_versions.pluck(:id, :created_at)
      expect(history.map { |_, at| at.to_date }.uniq.size).to eq(7)
      expect(plan.plan_versions.where("revision > 1").pluck(:agent_name)).to contain_exactly(nil, nil, "Codex", "Codex", described_class::AGENT_NAME, described_class::AGENT_NAME)
      expect(seeded_plan("demo-library").current_content).to include("(/_/analytics?days=7&ending=#{history.map(&:last).max.utc.to_date.iso8601})", plan.url_path)
      described_class.call
      expect(plan.plan_versions.pluck(:id, :created_at)).to eq(history)
    end

    it "seeds cross-library favorites once and keeps later visits and removals" do
      described_class.call
      own_document = seeded_plan("table-gallery")
      other_document = seeded_plan("spanish-brief")
      favorites = own_document.created_by_user.plan_favorites
      expect(favorites.recently_viewed.pluck(:plan_id)).to eq([ other_document.id, own_document.id ])
      expect(other_document.library).not_to eq(own_document.library)
      expect(seeded_plan("demo-library").current_content).to include("cross-library-favorites", "[Favorites](/_/favorites)")
      favorite = favorites.find_by!(plan: other_document)
      expect(Coplan::PlanFavorite.updated_since_view?(other_document,
        viewed_at: favorite.last_viewed_at, viewed_revision: favorite.last_viewed_revision)).to be(true)
      revision = other_document.current_revision

      described_class.call
      expect(favorites.count).to eq(2)
      expect(other_document.reload.current_revision).to eq(revision)

      favorites.find_by!(plan: other_document).destroy!
      visit_time = 1.hour.from_now.change(usec: 0)
      favorites.find_by!(plan: own_document).update!(last_viewed_at: visit_time)
      described_class.call
      expect(favorites.pluck(:plan_id, :last_viewed_at)).to eq([ [ own_document.id, visit_time ] ])
    end

    it "provides a retained deleted-comment scenario without recreating permanently deleted content on re-seed" do
      described_class.call
      document = seeded_plan("deleted-comments")
      expect(document.current_content.scan(/^# /).length).to eq(1)
      thread = document.comment_threads.sole
      deleted = thread.comments.find_by!(body_markdown: "Draft note retained for admin review.")
      expect(deleted).to be_deleted
      expect(thread.comments.kept.count).to eq(1)
      expect(seeded_plan("demo-library").current_content).to include(document.url_path)

      described_class.call
      expect(deleted.reload.body_markdown).to eq("Draft note retained for admin review.")
      expect(thread.comments.count).to eq(2)
      Coplan::Comments::PermanentlyDelete.call(comment: deleted, actor: document.created_by_user)
      described_class.call
      expect(thread.comments.count).to eq(1)
      expect(Coplan::Comment.exists?(deleted.id)).to be(false)
    end

    it "provides the canonical title demo and preserves subsequent edits on reseeding" do
      described_class.call
      document = seeded_plan("document-title")
      expect(document.current_content.scan(/^# /).length).to eq(1)
      expect(document.title).to eq("One document, one title")
      retitle_plan(document, "My renamed document")
      revision = document.current_revision
      described_class.call
      expect(document.reload.title).to eq("My renamed document")
      expect(document.current_revision).to eq(revision)
      expect(seeded_plan("demo-library").current_content).to include(document.url_path)
    end

    it "seeds visible text and fallback anchor examples without duplicating discussions" do
      described_class.call
      plan = seeded_plan("api-comment-anchors")
      threads = plan.comment_threads.order(:created_at).to_a
      expect(threads.map(&:rendered_anchor_text)).to contain_exactly(
        "Read the response.deadline field.", "Composer Reads the response.deadline field.",
        "No deadline means available.", "<!-- internal annotation -->")
      ids = threads.map(&:id).sort
      threads.last.resolve!(plan.created_by_user)
      described_class.call
      expect(plan.comment_threads.pluck(:id).sort).to eq(ids)
      expect(threads.last.reload.status).to eq("resolved")
    end

    it "provides repeated rendered text and preserves its discussion on re-seed" do
      described_class.call
      plan = seeded_plan("rendered-comment-anchors")
      expect(plan.comment_threads).to be_empty
      expect(plan.current_content).to include("<!-- notes: the", "https://example.com/the", "Read **the** foundations.", "Read the carts.")
      expect(seeded_plan("demo-library").current_content).to include("`rendered-comment-anchors`", "(/#{plan.url_path})")

      thread = plan.comment_threads.create!(plan_version: plan.current_plan_version,
        created_by_user: plan.created_by_user, anchor_text: "the", anchor_occurrence: 2, anchor_from_rendered_text: true)
      thread.comments.create!(author_type: "human", author_id: plan.created_by_user_id, body_markdown: "My carts feedback")
      thread.resolve!(plan.created_by_user)
      offset = thread.anchor_start
      expect(offset).to eq(plan.current_content.index("the carts"))

      described_class.call
      expect(plan.comment_threads.reload.pluck(:id)).to eq([ thread.id ])
      expect(thread.reload).to have_attributes(anchor_start: offset, status: "resolved")
      expect(thread.comments.sole.body_markdown).to eq("My carts feedback")
    end

    it "provides human, AI, unknown, and mixed writing examples and preserves edits when re-seeded" do
      described_class.call
      expect(seeded_plan("writing-human").writing_provenance_summary.dig("shares", "human")).to eq(1.0)
      legacy = seeded_plan("writing-legacy")
      expect(legacy.writing_provenance_summary.dig("shares", "human")).to eq(1.0)
      expect(legacy.writing_provenance_backfill).to eq("legacy_revision" => 1, "revision" => 1, "finalized_revision" => 1, "policy_version" => Coplan::Plans::WritingProvenance::HISTORY_POLICY)
      early = seeded_plan("writing-legacy-unknown")
      expect(early.writing_provenance_summary.dig("shares", "unknown")).to eq(1.0)
      expect(early.current_plan_version.created_at).to eq(Time.utc(2026, 7, 9))
      ai = seeded_plan("writing-ai")
      expect(ai.writing_provenance_summary.dig("shares", "ai")).to eq(1.0)
      expect(ai.writing_provenance_summary.fetch("contributors").first).to include("harness" => "claude-code")
      expect(seeded_plan("writing-unknown").writing_provenance_summary.dig("shares", "unknown")).to eq(1.0)
      mixed = seeded_plan("writing-mixed")
      expect(mixed.writing_provenance_summary.fetch("counts").values).to all(be_positive)
      expect(mixed.current_revision).to eq(2)
      edited = seeded_plan("writing-word-edit")
      expect(edited.current_content).to include("may not retry")
      expect(edited.writing_provenance_summary.dig("counts", "human")).to eq(3)
      expect(edited.current_plan_version.writing_provenance.fetch("sources").values).to include(include("kind" => "human", "origin_revision" => 2, "user_name" => "Hampton"))
      expect(seeded_plan("demo-library").writing_provenance_summary.dig("counts", "ai")).to be_positive
      expect(seeded_plan("mixed-slides").writing_provenance_summary.dig("counts", "ai")).to be_positive
      counts = mixed.writing_provenance_summary.deep_dup
      described_class.call
      expect(mixed.reload.writing_provenance_summary).to eq(counts)
      legacy_summary = legacy.writing_provenance_summary.deep_dup
      expect(legacy.reload.writing_provenance_summary).to eq(legacy_summary)
      expect(early.reload.writing_provenance_summary.dig("shares", "unknown")).to eq(1.0)
      Coplan::Plans::ReplaceContent.call(plan: mixed, new_content: "My local revision", base_revision: mixed.current_revision,
        actor_type: "human", actor_id: mixed.created_by_user_id)
      described_class.call
      expect(mixed.reload.current_content).to eq("# #{mixed.title}\n\nMy local revision")
      expect(seeded_plan("demo-library").current_content).to include("Writing sources", mixed.url_path)
    end

    it "seeds crowded discussions and slide anchors while preserving review activity" do
      described_class.call
      plan = seeded_plan("discussion-margins")
      expect(plan.comment_threads.count).to eq(8)
      receipt = plan.comment_threads.find_by!(anchor_text: "receipt")
      expect(receipt.comments.count).to eq(3)
      expect(receipt.comments.pluck(:author_id).uniq.size).to eq(3)
      expect(plan.comment_threads.find_by!(anchor_text: "resolved example")).to be_closed
      expect(plan.comment_threads.pluck(:anchor_text)).to include("first slide discussion", "second slide discussion")
      receipt.resolve!(plan.created_by_user)
      receipt.comments.last.update!(body_markdown: "My local reply")
      described_class.call
      expect(plan.comment_threads.count).to eq(8)
      expect(receipt.reload).to be_closed
      expect(receipt.comments.count).to eq(3)
      expect(receipt.comments.last.body_markdown).to eq("My local reply")
      expect(seeded_plan("demo-library").current_content).to include(plan.url_path)
    end

    it "seeds a long nested outline with discussions in sub-sections and preserves edits on re-seed" do
      described_class.call
      plan = seeded_plan("nested-outline")
      expect(plan.current_content.scan(/^## \d+\. /).size).to eq(10)
      expect(plan.current_content.scan(/^### \d+\.\d+ /).size).to be >= 30
      expect(plan.current_content).to include("#### 4.2.1 Retry ownership", "##### 4.2.1.1 Recovering after a timeout", "###### 4.2.1.1.1 Reuse the original key")
      expect(plan.comment_threads.where(status: "open").pluck(:anchor_text)).to contain_exactly(
        "idempotency key scoped to the cart", "Keys expire after twenty-four hours",
        "older than thirty minutes", "a reason for every order change")
      plan.comment_threads.find_by!(anchor_text: "older than thirty minutes").resolve!(plan.created_by_user)
      Coplan::Plans::ReplaceContent.call(plan: plan, new_content: "#{plan.current_content}\n## 11. Appendix\n\nLocal notes.\n",
        base_revision: plan.current_revision, actor_type: "human", actor_id: plan.created_by_user_id)
      revision = plan.reload.current_revision
      described_class.call
      expect(plan.reload.current_revision).to eq(revision)
      expect(plan.comment_threads.count).to eq(4)
      expect(plan.comment_threads.find_by!(anchor_text: "older than thirty minutes")).to be_closed
      expect(seeded_plan("demo-library").current_content).to include(plan.url_path)
    end

    def seeded_plan(key)
      Coplan::Plan.all.detect { |plan| plan.metadata.to_h["development_seed_key"] == key }
    end

    it "keeps moved writing attributed to its original author and preserves it on re-seed" do
      described_class.call
      moved = seeded_plan("writing-moved")
      expect(moved.current_revision).to eq(3)
      expect(moved.current_content.index("## Proposal")).to be < moved.current_content.index("## Current Architecture")
      expect(moved.writing_provenance_summary.dig("shares", "human")).to eq(1.0)
      expect(moved.writing_provenance_summary.fetch("contributors")).to contain_exactly(include("user_name" => "Hampton", "kind" => "human"))
      expect(moved.current_plan_version.writing_provenance.fetch("sources").values).to include(include("origin_revision" => 1, "user_name" => "Hampton"))
      summary = moved.writing_provenance_summary.deep_dup
      described_class.call
      expect(moved.reload.current_revision).to eq(3)
      expect(moved.writing_provenance_summary).to eq(summary)
      Coplan::Plans::ReplaceContent.call(plan: moved, new_content: "My own revised arrangement", base_revision: 3,
        actor_type: "human", actor_id: moved.created_by_user_id)
      described_class.call
      expect(moved.reload.current_content).to eq("# #{moved.title}\n\nMy own revised arrangement")
      expect(seeded_plan("demo-library").current_content).to include(moved.url_path)
    end

    it "refuses non-local environments before creating data" do
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("production"))

      expect { described_class.call }.to raise_error(/only available in development and test/)
      expect(Coplan::User.count).to eq(0)
      expect(Coplan::Plan.count).to eq(0)
    end

    it "creates fixed demo logins and a linked index of every named scenario" do
      described_class.call(base_url: "http://localhost:3100")

      expect(Coplan::User.find_by!(email: "hampton@example.com").external_id).to eq("seed:hampton")
      expect(Coplan::User.find_by!(email: "alex@example.com")).to be_admin
      catalog = seeded_plan("demo-library")
      expect(catalog.current_content).to include("missing-page", "(/_/not-found)")
      described_class::DOCUMENTS.each do |definition|
        plan = seeded_plan(definition.fetch(:key))
        expect(catalog.current_content).to include("(/#{plan.url_path})")
        expect(plan.current_content).not_to match(/lorem ipsum/i)
        decoded_path = URI::DEFAULT_PARSER.unescape(plan.url_path)
        expect(Coplan::Urls::Resolve.call(handle: decoded_path.split("/").first,
          slug_path: decoded_path.split("/").drop(1).join("/")).plan).to eq(plan)
      end
      expect(seeded_plan("collab-showcase").references.find_by(reference_type: "plan").url).to start_with("http://localhost:3100/")
      described_class.call(base_url: "http://localhost:3100")
      expect(catalog.reload.current_content).to include("missing-page", "(/_/not-found)")
    end

    it "seeds a private document redirect and preserves subsequent edits on re-seed" do
      described_class.call
      draft = seeded_plan("draft-notes")
      old_path = "hampton/personal-notes/untitled-thoughts-on-activation"
      expect(draft).to be_draft
      expect(draft.title).to eq(described_class::PRIVATE_RETITLED_DOCUMENT_TO)
      expect(Coplan::UrlAlias.rewrite(old_path)).to eq(draft.url_path)
      expect(draft.current_content).to include("[original link](./untitled-thoughts-on-activation)")
      expect(seeded_plan("demo-library").current_content).to include("(/#{draft.url_path})")

      retitle_plan(draft, "My activation notes")
      Coplan::Plans::ReplaceContent.call(plan: draft, new_content: "My local revision",
        base_revision: draft.current_revision, actor_type: "human", actor_id: draft.created_by_user_id)
      aliases = Coplan::UrlAlias.count
      described_class.call

      expect(draft.reload.title).to eq("My activation notes")
      expect(draft.current_content).to eq("# #{draft.title}\n\nMy local revision")
      expect(draft).to be_draft
      expect(Coplan::UrlAlias.count).to eq(aliases)
      expect(Coplan::UrlAlias.rewrite(old_path)).to eq(draft.url_path)
    end

    it "preserves a pre-existing private demo with its original title and edited content" do
      author = create(:coplan_user, external_id: "seed:hampton", username: "hampton", email: "hampton@example.com")
      draft = create(:plan, :draft, created_by_user: author,
        title: described_class::PRIVATE_RETITLED_DOCUMENT_FROM,
        metadata: { "development_seed_key" => "draft-notes" })
      Coplan::Plans::ReplaceContent.call(plan: draft, new_content: "My existing local content",
        base_revision: draft.current_revision, actor_type: "human", actor_id: author.id)

      2.times { described_class.call }

      expect(draft.reload.title).to eq(described_class::PRIVATE_RETITLED_DOCUMENT_FROM)
      expect(draft.current_content).to eq("# #{draft.title}\n\nMy existing local content")
      expect(draft).to be_draft
      expect(Coplan::UrlAlias.where(path: draft.url_path)).not_to exist
    end

    it "seeds agent access with paginated history and preserves user revocations" do
      described_class.call
      user = Coplan::User.find_by!(email: "hampton@example.com")
      tokens = user.api_tokens.where("name LIKE ?", "Demo: %")
      expect(tokens.count).to eq(32)
      expect(tokens.personal.count).to eq(1)
      expect(tokens.sessions.usable.count).to eq(3)
      expect(tokens.sessions.where.not(id: tokens.usable.select(:id)).count).to eq(28)
      expect(seeded_plan("demo-library").current_content).to include("agent-access", "(/_/settings)")
      parent = tokens.personal.first
      child = tokens.find_by!(name: "Demo: Design review")
      expect(child.parent).to eq(parent)
      expect(child.metadata).to include("harness" => "claude-code", "model" => "Demo model")
      expiry = child.expires_at
      parent.revoke!
      described_class.call
      expect(tokens.count).to eq(32)
      expect(child.reload).to be_revoked
      expect(child.expires_at).to eq(expiry)
      expect(parent.reload).to be_revoked
    end

    it "seeds browser connection previews without redeemable secrets and preserves decisions" do
      described_class.call
      request = Coplan::AgentConnectionRequest.for_user_code("C0DEC-0FFEE")
      expect(request).to be_pending
      expect(Coplan::AgentConnectionRequest.for_user_code("DEAD0-BEEF0")).to be_expired
      expect(Coplan::AgentConnectionRequest.for_user_code("DEC11-0ED00").status).to eq("denied")
      expect(seeded_plan("demo-library").current_content).to include("agent-connection", "user_code=C0DEC-0FFEE")
      user = Coplan::User.find_by!(email: "hampton@example.com")
      request.decide!(user: user, approve: false)
      expiry = request.expires_at
      described_class.call
      expect(Coplan::AgentConnectionRequest.count).to eq(3)
      expect(request.reload.status).to eq("denied")
      expect(request.expires_at).to eq(expiry)
    end

    it "ships every demo content file and the installer inside the engine gem" do
      specification = Gem::Specification.load(Coplan::Engine.root.join("coplan.gemspec").to_s)
      expect(specification.files).to include("lib/coplan/development_seed.rb")
      expect(specification.files).to include("app/assets/images/coplan/demo-logo.png")
      described_class::DOCUMENTS.each do |definition|
        key = definition[:fixture] || definition.fetch(:key)
        expect(specification.files).to include("db/demo/content/#{key}.md")
      end
    end

    it "covers content surfaces, structural discussions, references, and every shipped plan type" do
      described_class.call
      plans = Coplan::Plan.where.not(id: seeded_plan("demo-library").id)
      expect(plans.map { |plan| plan.plan_type.name }.uniq.sort).to eq(Coplan::PlanType::CREATION_ORDER.sort)
      catalog = seeded_plan("demo-library").current_content
      expect(catalog.index("## Diagrams")).to be < catalog.index("## Review scenarios")
      Coplan::PlanType::CREATION_ORDER.each { |name| expect(catalog).to include("**#{name}**") }

      flow = seeded_plan("diagram-comments")
      expect(flow.comment_threads.pluck(:anchor_kind).sort).to eq(%w[mermaid_edge mermaid_node])
      %w[entity-relationships class-model long-title mobile-checkout].each do |key|
        expect(seeded_plan(key).comment_threads.where(anchor_kind: "mermaid_diagram").count).to eq(1)
      end
      expect(seeded_plan("table-gallery").comment_threads.where(anchor_kind: "table_cell").count).to eq(1)
      [ flow, seeded_plan("table-gallery") ].each do |plan|
        ranges = Coplan::Plans::SourceTargets.new(plan.current_content).ranges
        plan.comment_threads.each do |thread|
          expect(ranges).to include([ thread.anchor_kind, thread.anchor_start, thread.anchor_end ])
        end
      end
      single = Coplan::ContentRegions::Split.call(seeded_plan("single-slide").current_content)
      expect(single.regions.count { |region| region.kind == :presentation }).to eq(1)
      mixed = Coplan::ContentRegions::Split.call(seeded_plan("mixed-slides").current_content)
      expect(mixed.regions.map(&:kind)).to eq(%i[document presentation document presentation document])
      gallery = seeded_plan("reference-gallery")
      expect(gallery.references.pluck(:reference_type).uniq.sort).to eq(Coplan::Reference::REFERENCE_TYPES.sort)
      expect(gallery.references.find_by!(reference_type: "plan").target_plan).to eq(flow)
      expect(gallery.references.explicit.count).to eq(1)
      expect(gallery.current_content).not_to include("{{demo_document_url}}")
      expect(seeded_plan("mixed-slides").current_content).to include(described_class.demo_logo_url)
      expect(seeded_plan("formatting-gallery").current_content).not_to include("{{demo_logo_url}}", "/coplan-logo.png")
      formatting = seeded_plan("formatting-gallery")
      formatting_content = formatting.current_content
      expect(formatting_content).to include("<!-- Template guidance:", "hidden when reading. -->")
      expect(formatting_content).to include("## Try bullet editing", "Press Backspace", "Press Backspace again", "- Try continuing this list with Enter")
      expect(formatting_content).to include("## Try comments", "choose Comment", "Enter to start normal text", "Use Shift-Enter", "clear its text and press Backspace again", "~~strikethrough~~", "[@alex](mention:alex)", "- [x] Define a receipt", "- [ ] Inspect retry metrics")
      expect(formatting_content).to include("- Item with a table.", "  | Alpha | Ready |", "blank item after this table")
      expect(formatting_content).to include("## Try numbered and lettered lists", "1) First numbered step.", "A) First uppercase lettered step.", "a) First lowercase lettered step.")

      links_content = seeded_plan("comment-links").current_content
      expect(links_content).to include("# Link selected text in comments", "Cmd+K", "Cancel link", "https://example.com/search?q=)", "floating link picker", "codex://threads/example")

      thread_count = Coplan::CommentThread.count
      reference_count = gallery.references.count
      described_class.call
      expect(Coplan::CommentThread.count).to eq(thread_count)
      expect(gallery.references.count).to eq(reference_count)
      expect(formatting.reload.current_revision).to eq(1)
      expect(formatting.current_content).to eq(formatting_content)
      expect(seeded_plan("comment-links").current_content).to eq(links_content)
    end

    it "seeds discussions with reactions and preserves reaction changes on re-seed" do
      described_class.call
      hampton = Coplan::User.find_by!(email: "hampton@example.com")
      plan = seeded_plan("comment-reactions")
      expect(seeded_plan("demo-library").current_content).to include("## Discussions", plan.url_path, "`comment-reactions`")

      comments = Coplan::Comment.where(comment_thread: plan.comment_threads)
      reactions = Coplan::CommentReaction.where(comment: comments)
      expect(plan.comment_threads.count).to eq(3)
      expect(reactions.distinct.pluck(:kind).sort).to eq(Coplan::CommentReaction::KINDS.keys.sort)
      expect(reactions.where(user: hampton)).to be_present
      expect(comments.where.not(id: reactions.where(user: hampton).select(:comment_id))).to be_present

      removed = reactions.find_by!(user: hampton, kind: "thumbs_up")
      removed.destroy!
      count = reactions.count
      described_class.call
      expect(plan.comment_threads.count).to eq(3)
      expect(reactions.count).to eq(count)
      expect(reactions.where(user: hampton, kind: "thumbs_up")).to be_empty
    end

    it "refuses to take over an existing login and rolls back the seed" do
      existing = create(:coplan_user, email: "hampton@example.com", name: "Existing person")
      expect { described_class.call }.to raise_error(ArgumentError, /dedicated development database/)
      expect(existing.reload.name).to eq("Existing person")
      expect(Coplan::User.count).to eq(1)
      expect(Coplan::Plan.count).to eq(0)
    end

    it "seeds the file upload tryout and preserves uploaded files and embeds on reseeding" do
      described_class.call
      plan = seeded_plan("file-uploads")
      expect(plan.current_content).to include("Drop the same file twice", "one stored copy", "**Done** waits for uploads")
      expect(plan.current_content).to include("the editor stays open", "**Dismiss** the error", "earlier errors visible until dismissed")
      expect(plan.attachments.count).to eq(0)
      expect(seeded_plan("demo-library").current_content).to include("(/#{plan.url_path})")
      file = Rack::Test::UploadedFile.new(Rails.root.join("spec/fixtures/files/sample.png"), "image/png")
      uploaded = Coplan::Plans::AddAttachment.call(plan: plan, file: file, user: plan.created_by_user)
      expect(uploaded).to be_success
      url = Rails.application.routes.url_helpers.rails_blob_path(uploaded.attachment.blob, only_path: true)
      content = "#{plan.current_content}\n\n![sample.png](#{url})\n"
      Coplan::Plans::ReplaceContent.call(plan: plan, new_content: content,
        base_revision: plan.current_revision, actor_type: "human", actor_id: plan.created_by_user_id)
      revision = plan.current_revision
      described_class.call
      expect(plan.reload.current_revision).to eq(revision)
      expect(plan.current_content).to eq(content)
      expect(plan.attachments_attachments.pluck(:id)).to eq([ uploaded.attachment.id ])
    end

    it "seeds image resizing once and preserves a person's saved image width" do
      described_class.call
      plan = seeded_plan("image-resizing")
      expect(plan.current_content).to include(described_class.demo_logo_url, 'width="320"', "![Coplan logo at natural width]")
      expect(plan.current_content).to include("This text starts at the top beside", "This paragraph deliberately starts below", "**Shift+Enter**", "**Enter**")
      expect(plan.current_content).to include("## Pasting images", "even if the other app displayed a thumbnail")
      expect(plan.current_content).to include("## Dropping files into the editor", "download links", "**Done** waits for uploads", "remain in **Attachments**")
      expect(plan.current_content).to include("Drop the same file twice", "one stored copy", "Different contents stay separate")
      expect(seeded_plan("demo-library").current_content).to include("(/#{plan.url_path})")
      revision = plan.current_revision
      described_class.call
      expect(plan.reload.current_revision).to eq(revision)

      resized = plan.current_content.sub('width="320"', 'width="240"')
      Coplan::Plans::ReplaceContent.call(plan: plan, new_content: resized,
        base_revision: plan.current_revision, actor_type: "human", actor_id: plan.created_by_user_id)
      described_class.call
      expect(plan.reload.current_content).to eq(resized)
    end

    it "pins the diagram gallery and preserves local changes on re-seed" do
      described_class.call
      plan = seeded_plan("diagram-gallery")
      expect(seeded_plan("demo-library").current_content).to include("(/#{plan.url_path})")
      expect(plan.current_content).to include("#payment-path", "#retry", "#fanout", "#scanner", "#timing", "#symbols")
      catalog = plan.current_plan_version.component_catalog
      expect(catalog.dig("types", "diagram", "uses")).to eq([ "diagrams@1" ])
      digest = catalog.dig("libraries", "diagrams@1", "sha256")
      expect(Coplan::ComponentBundle.find(digest).source).to eq(Coplan::DiagramComponent::SOURCE)

      Coplan::Plans::ReplaceContent.call(plan: plan, new_content: plan.current_content.sub("Terminal 04", "Terminal 05"),
        base_revision: plan.current_revision, actor_type: "human", actor_id: plan.created_by_user_id)
      version = plan.reload.current_plan_version
      described_class.call
      expect(plan.reload.current_plan_version).to eq(version)
      expect(plan.current_content).to include("Terminal 05")
    end

    it "lists the arrow examples and keeps their pinned script on re-seed" do
      described_class.call
      plan = seeded_plan("diagram-script")
      expect(seeded_plan("demo-library").current_content).to include("(/#{plan.url_path})")
      expect(plan.current_content).to include("#seat-race", "#delivery-policy", "#job-paths", "#event-detail",
        "(/agent-instructions/diagrams/script)", "(/agent-instructions/components/preview)")
      version = plan.current_plan_version
      digest = version.component_catalog.dig("libraries", "diagram-script@1", "sha256")
      expect(Coplan::ComponentBundle.find(digest).source).to eq(Coplan::DiagramComponent.source("diagrams/script.js"))
      described_class.call
      expect(plan.reload.current_plan_version).to eq(version)
    end

    it "pins the payment lab modules, lists the lab and preserves changes on re-seed" do
      described_class.call
      plan = seeded_plan("diagram-systems")
      expect(seeded_plan("demo-library").current_content).to include("(/#{plan.url_path})")
      expect(plan.current_content).to include("#outcomes", "#infrastructure", "#lifecycle", "#handoff", "#records", "#custom-card")
      expect(plan.current_content).to include("/agent-instructions/components/preview", "components.js", "Coplan.run")
      libraries = plan.current_plan_version.component_catalog.fetch("libraries")
      expect(libraries.keys).to match_array(%w[diagrams@1 diagram-drawing@1 diagram-layouts@1 diagram-playback@1
        diagram-architecture@1 diagram-explore@1 diagram-states@1 diagram-models@1])
      core = seeded_plan("diagram-gallery").current_plan_version.component_catalog.fetch("libraries")
      expect(core.keys).to match_array(%w[diagrams@1 diagram-drawing@1 diagram-layouts@1 diagram-playback@1])
      expect(core.fetch("diagrams@1").fetch("uses")).to match_array(core.keys - [ "diagrams@1" ])
      Coplan::Plans::ReplaceContent.call(plan: plan, new_content: plan.current_content.sub("Terminal 04", "Terminal 06"),
        base_revision: plan.current_revision, actor_type: "human", actor_id: plan.created_by_user_id)
      version = plan.reload.current_plan_version
      described_class.call
      expect(plan.reload.current_plan_version).to eq(version)
      expect(plan.current_content).to include("Terminal 06")
    end

    it "seeds and preserves the interactive components example" do
      described_class.call
      plan = seeded_plan("interactive-components")
      revision = plan.current_revision
      expect(plan.current_content).to include("<svg", "+ → Component → Base", "Quick guide", "drag across the result")
      expect(plan.current_plan_version.component_catalog).to eq({ "types" => {}, "libraries" => {} })
      expect(seeded_plan("demo-library").current_content).to include("(/#{plan.url_path})")
      described_class.call
      expect(plan.reload.current_revision).to eq(revision)
    end

    it "files the stress workloads in the demo index and preserves their revision on re-seed" do
      described_class.call
      plan = seeded_plan("component-stress-lab")
      expect(plan.current_content).to include("#service-map", "#queue-saturation", "Run simulation")
      expect(seeded_plan("demo-library").current_content).to include("(/#{plan.url_path})")
      revision = plan.current_revision
      described_class.call
      expect(plan.reload.current_revision).to eq(revision)
    end

    it "seeds the callout gallery once with every callout type and preserves a person's edits" do
      described_class.call
      plan = seeded_plan("callout-gallery")
      expect(plan.title).to eq("Callouts: notes, tips, and warnings")
      expect(plan.current_content).to include("> [!SUMMARY]", "> [!IMPORTANT] Decision needed", "> [!NOTE]", "> [!TIP]", "> [!WARNING]", "> [!CAUTION]")
      expect(plan.current_content).to include("> [!QUESTION]", "> Storage is cheap; the backup window is not.")
      expect(seeded_plan("demo-library").current_content).to include("(/#{plan.url_path})")

      html = ApplicationController.helpers.render_markdown(plan.current_content)
      types = Nokogiri::HTML::DocumentFragment.parse(html).css(".callout").map { |node| node["class"].delete_prefix("callout callout--") }
      expect(types).to eq(%w[summary important note tip warning caution tip warning])
      expect(plan.current_content).to include('> \\[!NOTE]', 'theme="coplan"', 'theme="graphite"')

      revision = plan.current_revision
      described_class.call
      expect(plan.reload.current_revision).to eq(revision)

      edited = plan.current_content.sub("> [!TIP]", "> [!NOTE]")
      Coplan::Plans::ReplaceContent.call(plan: plan, new_content: edited,
        base_revision: plan.current_revision, actor_type: "human", actor_id: plan.created_by_user_id)
      described_class.call
      expect(plan.reload.current_content).to eq(edited)
    end

    it "seeds the math gallery with every math form and preserves edits on re-seed" do
      described_class.call
      plan = seeded_plan("math-gallery")
      expect(plan.title).to eq("Math: estimating a retry budget")
      expect(seeded_plan("demo-library").current_content).to include("(/#{plan.url_path})")

      html = Nokogiri::HTML::DocumentFragment.parse(ApplicationController.helpers.render_markdown(plan.current_content))
      math = html.css("[data-math-style]")
      expect(math.map(&:name).tally).to include("span" => be >= 10, "code" => 1, "pre" => 1)
      expect(math.map { |node| node["data-math-style"] }).to include("inline", "display")
      expect(html.css("li [data-math-style], td [data-math-style], th [data-math-style]")).not_to be_empty
      expect(math.map(&:text)).to include("\\frac{1}{")
      expect(html.at_css("p:contains('Each retry costs')").text).to include("$0.002", "$5", "$10", "$25")
      expect(html.css("code:not([data-math-style])").map(&:text).join).to include('"$RETRY_LIMIT"', "$((6 * 32))")
      decks = Coplan::ContentRegions::Split.call(plan.current_content).regions.select { |region| region.kind == :presentation }
      expect(decks.size).to eq(1)
      classification = Coplan::Slideshows::Classify.call(decks.first.source)
      expect(classification.pattern).to eq(:content)
      expect(classification.step).to eq(2)

      revision = plan.current_revision
      described_class.call
      expect(plan.reload.current_revision).to eq(revision)
      edited = plan.current_content.sub("$p^n$.", "$p^{n}$.")
      Coplan::Plans::ReplaceContent.call(plan: plan, new_content: edited,
        base_revision: plan.current_revision, actor_type: "human", actor_id: plan.created_by_user_id)
      described_class.call
      expect(plan.reload.current_content).to eq(edited)
    end

    it "upgrades only untouched host image URLs and preserves edited image examples" do
      described_class.call
      plan = seeded_plan("pattern-showcase")
      legacy = plan.current_content.gsub(described_class.demo_logo_url, "/coplan-logo.png")
      Coplan::Plans::ReplaceContent.call(plan: plan, new_content: legacy,
        base_revision: plan.current_revision, actor_type: "system", actor_id: plan.created_by_user_id)
      described_class.call
      expect(plan.reload.current_content).to include(described_class.demo_logo_url)

      edited = "#{legacy}\n\nMy own speaker notes."
      Coplan::Plans::ReplaceContent.call(plan: plan, new_content: edited,
        base_revision: plan.current_revision, actor_type: "human", actor_id: plan.created_by_user_id)
      described_class.call
      expect(plan.reload.current_content).to eq(edited)
    end

    it "supports links and references for a mounted engine" do
      described_class.call(base_url: "http://localhost:3100/coplan")
      expect(seeded_plan("diagram-script").current_content).to include("(/coplan/agent-instructions/diagrams/script)",
        "(/coplan/agent-instructions/components/preview)")
      expect(seeded_plan("diagram-systems").current_content).to include("(/coplan/agent-instructions/components/preview)",
        "(/coplan/agent-tools/components.js?type=diagram&uses=diagram-architecture@1+diagram-explore@1)")
      expect(seeded_plan("demo-library").current_content).to include("(/coplan/hampton/")
      reference = seeded_plan("collab-showcase").references.find_by!(reference_type: "plan")
      expect(reference.target_plan).to eq(seeded_plan("code-walkthrough"))
      expect(reference.url).to start_with("http://localhost:3100/coplan/plans/")
    end

    it "upgrades the previous default owner without replacing their work" do
      legacy = create(:coplan_user, external_id: "seed:priya", username: "priya",
        email: "priya@example.com", name: "Priya Shah", metadata: { "development_seed" => true })
      library = legacy.library
      draft = create(:plan, created_by_user: legacy, title: "My local draft",
        metadata: { "development_seed_key" => "draft-notes" })
      content = draft.current_content

      described_class.call
      described_class.call

      expect(Coplan::User.find_by!(email: "hampton@example.com").id).to eq(legacy.id)
      expect(legacy.reload.external_id).to eq("seed:hampton")
      expect(library.reload.handle).to eq("hampton")
      expect(Coplan::UrlAlias.find_by!(path: "priya").target_path).to eq("hampton")
      expect(draft.reload.created_by_user_id).to eq(legacy.id)
      expect(draft.title).to eq("My local draft")
      expect(draft.current_content).to eq(content)
      expect(Coplan::User.count).to eq(described_class::USERS.size)
    end

    it "preserves the reassignment demo history and local decisions on reseeding" do
      described_class.call
      plan = seeded_plan("review-reassignment")
      alex = Coplan::User.find_by!(email: "alex@example.com")
      old = plan.review_requests.find_by!(reviewer: alex, status: "removed")
      fresh = plan.review_requests.current.find_by!(reviewer: alex)
      expect(old.latest_approval.note).to eq("The invitation audit trail is clear.")
      expect(fresh).to be_pending
      expect(fresh.review_responses).to be_empty
      expect(plan.review_requests.active.count).to eq(2)
      expect(plan.plan_events.where(event_type: "review_removed", after_value: old.id)).to exist
      expect(seeded_plan("demo-library").current_content).to include("review-reassignment")
      ids = plan.review_requests.pluck(:id)
      Coplan::Reviews::Respond.call(request: fresh, actor: alex, revision: plan.current_revision, decision: "approved")
      described_class.call
      expect(plan.review_requests.pluck(:id)).to match_array(ids)
      expect(fresh.reload.status).to eq("approved")
      expect(old.reload.review_responses.count).to eq(1)
    end

    it "seeds untouched, frequently edited, pending, and approved scenarios" do
      described_class.call
      untouched = seeded_plan("untouched-document")
      expect(untouched.current_revision).to eq(1)
      expect(untouched.comment_threads).to be_empty
      expect(untouched.plan_collaborators).to be_empty

      edited = seeded_plan("many-small-edits")
      expect(edited.current_revision).to eq(8)
      agent_edits = edited.plan_versions.where(actor_type: "local_agent").where("revision > 1")
      expect(agent_edits.count).to eq(7)
      expect(agent_edits.pluck(:api_token_id)).to all(be_present)
      expect(agent_edits.pluck(:operations_json)).to all(have_attributes(size: 1))
      expect(seeded_plan("demo-library").current_content).to include("choose v1 in From and v8 in To")
      expect(agent_edits.find_by!(revision: 7).change_summary).to be_nil
      expect(agent_edits.find_by!(revision: 8).history_line_changes).to eq([ 1, 1 ])

      changed = seeded_plan("changed-review")
      expect(changed.current_revision).to eq(2)
      expect(changed.review_requests.pluck(:status)).to eq(%w[pending pending])
      expect(changed.review_requests.pluck(:reset_reason)).to eq(%w[content_changed content_changed])
      expect(changed.review_requests.map(&:effective_response)).to all(be_nil)
      expect(changed.review_requests.map { |r| r.latest_approval.plan_version.revision }).to eq([ 1, 1 ])

      retained = seeded_plan("retained-review")
      expect(retained.current_revision).to eq(2)
      expect(retained.reset_reviews_on_change).to be(false)
      expect(retained.review_requests.map(&:review_status)).to eq(%w[approved approved])
      expect(retained.review_requests.map(&:effective_response)).to all(be_nil)
      retained_ids = retained.review_requests.pluck(:current_response_id)

      pending = seeded_plan("pending-review").plan_collaborators.approvers
      approved = seeded_plan("approved-review").plan_collaborators.approvers
      expect(pending.count).to eq(2)
      expect(pending.pluck(:approved_at)).to eq([ nil, nil ])
      expect(approved.count).to eq(2)
      expect(approved.pluck(:approved_at)).to all(be_present)

      pending_requests = seeded_plan("pending-review").review_requests
      approved_requests = seeded_plan("approved-review").review_requests
      expect(pending_requests.pluck(:status)).to eq(%w[pending pending])
      expect(approved_requests.pluck(:status)).to eq(%w[approved approved])
      expect(approved_requests.map(&:latest_approval)).to all(be_present)
      requested = pending_requests.first
      response = Coplan::Reviews::Respond.call(request: requested, actor: requested.reviewer,
        revision: requested.plan.current_revision, decision: "approved")

      pending.first.approve!
      thread = seeded_plan("collab-showcase").comment_threads.find_by!(status: "open")
      thread.resolve!(seeded_plan("collab-showcase").created_by_user)
      edited_content = edited.current_content + "\nA local follow-up after comparing revisions.\n"
      Coplan::Plans::ReplaceContent.call(plan: edited, new_content: edited_content,
        base_revision: edited.current_revision, actor_type: "human", actor_id: edited.created_by_user_id)
      described_class.call
      expect(requested.reload.latest_approval).to eq(response)
      expect(requested.review_responses.count).to eq(1)

      expect(pending.reload.where(approved_at: nil).count).to eq(1)
      expect(thread.reload.status).to eq("resolved")
      expect(edited.reload.current_revision).to eq(9)
      expect(edited.current_content).to eq(edited_content)
      expect(agent_edits.find_by!(revision: 7).change_summary).to be_nil
      expect(retained.reload.current_revision).to eq(2)
      expect(retained.review_requests.pluck(:current_response_id)).to match_array(retained_ids)
      expect(retained.reset_reviews_on_change).to be(false)
    end

    it "refreshes a generated index while preserving a locally edited index" do
      described_class.call
      plan = seeded_plan("api-gateway")
      retitle_plan(plan, "Gateway architecture, revised")
      described_class.call
      catalog = seeded_plan("demo-library")
      expect(catalog.current_content).to include("Gateway architecture, revised")

      Coplan::Plans::ReplaceContent.call(plan: catalog, new_content: "# My demo tour",
        base_revision: catalog.current_revision, actor_type: "human", actor_id: catalog.created_by_user_id)
      described_class.call
      expect(catalog.reload.current_content).to eq("# My demo tour")
    end

    it "retires old demo-only types while preserving their existing documents" do
      old_type = create(:plan_type, name: "RFC", metadata: { "development_seed" => true })
      existing = create(:plan, plan_type: old_type)

      described_class.call

      expect(old_type.reload).to be_retired_from_creation
      expect(existing.reload.plan_type).to eq(old_type)
      expect(Coplan::PlanType.creation_order(Coplan::PlanType.all).size).to eq(12)
    end

    it "preserves host-owned types whose names match legacy demos" do
      custom = create(:plan_type, name: "RFC")
      described_class.call
      expect(custom.reload).not_to be_retired_from_creation
      expect(Coplan::PlanType.creation_order(Coplan::PlanType.all)).to include(custom)
    end

    it "recognizes unmarked legacy types through their seeded documents" do
      owner = create(:coplan_user, external_id: "seed:alex", email: "alex@example.com")
      legacy = create(:plan_type, name: "RFC")
      plan = create(:plan, created_by_user: owner, plan_type: legacy,
        metadata: { "development_seed_key" => "api-gateway" })
      described_class.call
      expect(legacy.reload).to be_retired_from_creation
      expect(plan.reload.plan_type.name).to eq("Exploration")
    end

    it "keeps a legacy-named type active when host documents also use it" do
      owner = create(:coplan_user, external_id: "seed:alex", email: "alex@example.com")
      custom = create(:plan_type, name: "RFC")
      create(:plan, created_by_user: owner, plan_type: custom,
        metadata: { "development_seed_key" => "api-gateway" })
      host_plan = create(:plan, plan_type: custom)
      described_class.call
      expect(custom.reload).not_to be_retired_from_creation
      expect(host_plan.reload.plan_type).to eq(custom)
    end

    it "seeds a reading specimen with every content surface and each discussion state" do
      described_class.call
      plan = seeded_plan("reading-specimen")
      content = plan.current_content
      expect(content).to include("```sql", "```ruby", "```diff", "```yaml", "```text", "<details>", "- [x] ", "~~Exactly-once delivery~~",
        "[^incident]:", "[@alex](mention:alex)", "\n---\n", described_class.demo_logo_url)
      expect(content.scan("```mermaid").size).to eq(2)

      threads = plan.comment_threads
      expect(threads.where(anchor_kind: %w[mermaid_node table_cell]).pluck(:anchor_kind).sort).to eq(%w[mermaid_node table_cell])
      ranges = Coplan::Plans::SourceTargets.new(content).ranges
      threads.where.not(anchor_kind: nil).each do |thread|
        expect(ranges).to include([ thread.anchor_kind, thread.anchor_start, thread.anchor_end ])
      end
      prose = threads.where(anchor_kind: nil)
      expect(prose.where.not(anchor_text: nil).where.not(anchor_start: nil).count).to eq(3)
      expect(prose.where(anchor_text: nil).count).to eq(1)
      expect(prose.pluck(:status).tally).to eq("open" => 3, "resolved" => 1)
      answered = prose.detect { |thread| thread.comments.size == 2 }
      expect(answered.comments.last.author_type).to eq("local_agent")

      expect(seeded_plan("demo-library").current_content).to include("(/#{plan.url_path})", "`reading-specimen`", "drag the right edge")
      count = Coplan::Comment.count
      described_class.call
      expect(Coplan::Comment.count).to eq(count)
      expect(plan.reload.current_revision).to eq(1)
    end

    it "seeds discussions hidden in collapsed sections, including a nested one" do
      described_class.call
      plan = seeded_plan("collapsed-discussions")
      content = plan.current_content
      expect(content.scan("<details>").size).to eq(3)
      expect(content).not_to include("<details open")
      expect(seeded_plan("demo-library").current_content).to include("## Discussions", "(/#{plan.url_path})", "`collapsed-discussions`")

      threads = plan.comment_threads
      expect(threads.pluck(:status).tally).to eq("open" => 5, "resolved" => 1)
      anchors = threads.pluck(:anchor_text)
      anchors.each { |anchor| expect(content).to include(anchor) }
      measurements = content[%r{<summary>Raw measurements</summary>(.*?)\n## Options}m, 1]
      query_plan = content[%r{<summary>Query plan</summary>(.*?)</details>}m, 1]
      alternatives = content[%r{<summary>Alternatives considered</summary>(.*?)</details>}m, 1]
      expect(anchors.count { |anchor| measurements.include?(anchor) }).to eq(3)
      expect(query_plan).to include("filters item categories in memory")
      expect(anchors.count { |anchor| alternatives.include?(anchor) }).to eq(2)

      count = Coplan::CommentThread.count
      thread = threads.find_by!(anchor_text: "one discount rule query")
      thread.comments.first.update!(body_markdown: "My revised question")
      thread.resolve!(plan.created_by_user)
      described_class.call
      expect(Coplan::CommentThread.count).to eq(count)
      expect(thread.reload.status).to eq("resolved")
      expect(plan.reload.current_revision).to eq(1)
    end

    it "preserves edited and resolved seeded discussions on re-seeding" do
      described_class.call
      %w[collab-showcase diagram-comments table-gallery reading-specimen].each do |key|
        plan = seeded_plan(key)
        plan.comment_threads.each do |thread|
          thread.comments.first.update!(body_markdown: "My revised feedback")
          thread.resolve!(plan.created_by_user) if thread.status == "open"
        end
      end
      count = Coplan::CommentThread.count
      # Simulate a pre-upgrade dataset with edited comments but no UUID map.
      %w[collab-showcase diagram-comments table-gallery reading-specimen].each do |key|
        plan = seeded_plan(key)
        plan.update!(metadata: plan.metadata.except("development_seed_threads"))
      end
      described_class.call
      expect(Coplan::CommentThread.count).to eq(count)
      %w[collab-showcase diagram-comments table-gallery reading-specimen].each do |key|
        expect(seeded_plan(key).comment_threads.pluck(:status)).to all(eq("resolved"))
      end
    end

    %w[text general source].each do |kind|
      it "preserves an edited and resolved #{kind} seed discussion" do
        described_class.call
        plan = seeded_plan(kind == "source" ? "diagram-comments" : "collab-showcase")
        scope = plan.comment_threads
        thread = case kind
        when "source" then scope.where.not(anchor_kind: nil).first!
        when "general" then scope.where(anchor_kind: nil, anchor_text: nil).first!
        else scope.where(anchor_kind: nil).where.not(anchor_text: [ nil, "" ]).first!
        end
        comment = thread.comments.first!
        comment.update!(body_markdown: "My edited #{kind} discussion")
        thread.resolve!(plan.created_by_user) unless thread.status == "resolved"
        ids = plan.comment_threads.pluck(:id).sort
        notification_count = Coplan::Notification.count
        described_class.call
        expect(plan.comment_threads.pluck(:id).sort).to eq(ids)
        expect(thread.reload.status).to eq("resolved")
        expect(comment.reload.body_markdown).to eq("My edited #{kind} discussion")
        expect(Coplan::Notification.count).to eq(notification_count)
      end
    end

    it "creates a varied, idempotent development dataset" do
      described_class.call

      counts = [
        Coplan::User.count,
        Coplan::Plan.count,
        Coplan::Folder.count,
        Coplan::Tag.count,
        Coplan::PlanType.count,
        Coplan::PlanPlacement.count,
        Coplan::PlanVersion.count,
        Coplan::CommentThread.count,
        Coplan::Comment.count,
        Coplan::Reference.count,
        Coplan::LibraryEvent.count,
        Coplan::ApiToken.count,
        Coplan::PlanCollaborator.count
      ]
      generated_users = Coplan::User.order(:external_id).pluck(:name, :email, :title, :team)

      described_class.call

      expect([
        Coplan::User.count,
        Coplan::Plan.count,
        Coplan::Folder.count,
        Coplan::Tag.count,
        Coplan::PlanType.count,
        Coplan::PlanPlacement.count,
        Coplan::PlanVersion.count,
        Coplan::CommentThread.count,
        Coplan::Comment.count,
        Coplan::Reference.count,
        Coplan::LibraryEvent.count,
        Coplan::ApiToken.count,
        Coplan::PlanCollaborator.count
      ]).to eq(counts)
      expect(Coplan::User.order(:external_id).pluck(:name, :email, :title, :team)).to eq(generated_users)

      seeded_plans = Coplan::Plan.select { |plan| plan.metadata.to_h.key?("development_seed_key") }
      expect(seeded_plans.size).to be >= 12
      expect(seeded_plans.map(&:visibility)).to include("draft", "published")
      expect(seeded_plans).to include(be_archived)
      expect(seeded_plans.map { |plan| plan.plan_type.name }.uniq.size).to be >= 7
      expect(Coplan::PlanType.pluck(:name).sort).to eq(Coplan::PlanType::CREATION_ORDER.sort)
      expect(seeded_plans.flat_map(&:tag_names).uniq.size).to be >= 12
      expect(seeded_plans.map(&:title)).to include(a_string_matching(/信頼性/), a_string_matching(/تقليل/))

      long_document = seeded_plans.find { |plan| plan.metadata["development_seed_key"] == "long-mobile-toc" }
      expect(long_document.current_content.scan(/^## /).size).to be >= 30
      expect(seeded_plans.count { |plan| plan.current_content.include?("```mermaid") }).to be >= 3
      expect(Coplan::Folder.where.not(parent_id: nil)).to exist
    end

    it "seeds a collaboration showcase covering attribution, comments, references, and library events" do
      described_class.call

      showcase = Coplan::Plan.find { |plan| plan.metadata.to_h["development_seed_key"] == "collab-showcase" }

      # An agent-attributed version with token provenance in the history.
      agent_version = showcase.plan_versions.find_by(actor_type: "local_agent")
      expect(agent_version.agent_name).to eq("Claude")
      expect(agent_version.api_token).to be_present
      expect(agent_version.actor_user).to eq(showcase.created_by_user)

      # Threads in every reviewer-facing state, all anchors resolved.
      threads = showcase.comment_threads
      expect(threads.pluck(:status)).to include("open", "resolved")
      expect(threads.where(anchor_text: nil)).to exist
      anchored = threads.where.not(anchor_text: nil)
      expect(anchored.pluck(:anchor_start)).to all(be_present)

      # Overlapping anchors: an open thread nested inside a resolved one.
      resolved = anchored.find_by(status: "resolved", created_by_user: Coplan::User.find_by!(username: "aiko"))
      nested = anchored.find_by(created_by_user: Coplan::User.find_by!(username: "noura"))
      expect(nested.anchor_start).to be > resolved.anchor_start
      expect(nested.anchor_end).to be <= resolved.anchor_end

      # An agent comment rendering as "Claude (via …)".
      agent_comment = Coplan::Comment.find_by(author_type: "local_agent")
      expect(agent_comment.agent_name).to eq("Claude")
      expect(agent_comment.api_token).to be_present

      # Citations extracted from footnotes, a resolved plan reference, and
      # one explicitly curated resource.
      expect(showcase.references.extracted.where(reference_type: "link").count).to be >= 2
      plan_reference = showcase.references.find_by(reference_type: "plan")
      expect(plan_reference.target_plan).to be_present
      expect(showcase.references.explicit.pluck(:reference_type)).to eq([ "repository" ])

      # A grouped, agent-attributed organize run in the audit log.
      run_events = Coplan::LibraryEvent.where(run_id: described_class::AGENT_ORGANIZE_RUN_ID)
      expect(run_events.count).to eq(3)
      expect(run_events.pluck(:actor_type).uniq).to eq([ "local_agent" ])
      expect(run_events.pluck(:agent_name).uniq).to eq([ "Claude" ])
      expect(run_events.pluck(:api_token_id)).to all(be_present)

      # Folder semantics agents can read.
      expect(Coplan::Folder.where.not(description: nil).count).to be >= 4
    end

    it "keeps review tasks and their responses when the reusable demo is reseeded" do
      described_class.call
      plan = seeded_plan("collab-showcase")
      requests = plan.review_requests.includes(:reviewer).index_by { |request| request.reviewer.username }
      expect(requests.transform_values(&:requirement)).to eq("alex" => "required", "sam" => "optional")
      request = requests.fetch("alex")
      response = Coplan::Reviews::Respond.call(request: request, actor: request.reviewer,
        revision: plan.current_revision, decision: "approved")

      described_class.call

      expect(plan.review_requests.pluck(:id)).to match_array(requests.values.map(&:id))
      expect(request.reload.latest_approval).to eq(response)
      expect(request.review_responses.count).to eq(1)
    end

    it "preserves edits to existing seed document content and titles" do
      described_class.call
      plan = Coplan::Plan.find { |candidate| candidate.metadata.to_h["development_seed_key"] == "api-gateway" }
      retitle_plan(plan, "Locally edited title")
      Coplan::Plans::ReplaceContent.call(plan: plan, new_content: "# Locally edited title\n\nLocally edited content",
        base_revision: plan.current_revision, actor_type: "human", actor_id: plan.created_by_user_id)
      formatting = seeded_plan("formatting-gallery")
      edited_notes = formatting.current_content.sub("Template guidance:", "My edited template guidance:")
      Coplan::Plans::ReplaceContent.call(plan: formatting, new_content: edited_notes,
        base_revision: formatting.current_revision, actor_type: "human", actor_id: formatting.created_by_user_id)

      described_class.call

      expect(plan.reload.title).to eq("Locally edited title")
      expect(plan.current_content).to eq("# Locally edited title\n\nLocally edited content")
      expect(formatting.reload.current_content).to eq(edited_notes)
    end
  end
end
