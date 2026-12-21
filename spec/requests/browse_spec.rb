require "rails_helper"

RSpec.describe "Browsable library URLs", type: :request do
  let(:author) { create(:coplan_user, username: "hampton") }
  let(:viewer) { create(:coplan_user, username: "viewer") }

  def place(plan, folder, actor: author)
    Coplan::Plans::Place.call(plan: plan, folder: folder, actor: actor)
    plan.reload
  end

  def revise(plan, content, actor: author)
    Coplan::Plans::ReplaceContent.call(
      plan: plan.reload, new_content: content,
      base_revision: plan.current_revision,
      actor_type: "human", actor_id: actor.id
    )
  end

  describe "a user named rails" do
    let(:author) { create(:coplan_user, username: "rails") }

    it "still serves ordinary plans outside the Active Storage namespace" do
      plan = create(:plan, :published, created_by_user: author, title: "Ordinary plan")
      sign_in_as(viewer)

      get plan_page_path(plan)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Ordinary plan")
    end
  end

  it "opens a plan for a viewer whose host username is binary-tagged and library is missing" do
    plan = create(:plan, :published, created_by_user: author, title: "Shared roadmap")
    Coplan::Library.where(owner: viewer).delete_all
    allow(Coplan.configuration).to receive(:authenticate).and_return(->(_request) {
      { external_id: viewer.external_id, name: viewer.name, username: "viewer".b }
    })

    get plan_page_path(plan)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Shared roadmap")
    expect(Coplan::Library.find_by!(owner: viewer).handle).to eq("viewer")
  end

  it "creates a person's library on their first Coplan request" do
    newcomer = create(:coplan_user, username: "newcomer")
    expect(Coplan::Library.where(owner: newcomer)).not_to exist
    sign_in_as(newcomer)
    expect(Coplan::Library.where(owner: newcomer)).not_to exist

    get root_path

    expect(response).to have_http_status(:ok)
    expect(Coplan::Library.where(owner: newcomer).count).to eq(1)
  end

  describe "every prefix is a real page" do
    let!(:folder) { create(:folder, name: "LiveOrder", created_by_user: author) }
    let!(:nested) { create(:folder, name: "Q3", parent: folder, created_by_user: author) }
    let!(:plan) do
      create(:plan, :published, created_by_user: author, title: "LiveOrder Cart Roadmap")
        .tap { |p| place(p, nested) }
    end

    before { sign_in_as(viewer) }

    it "uses one read decision for the canonical page, including its template" do
      policy = double("policy")
      allow(Coplan.configuration).to receive(:document_processor).and_return(policy)
      expect(policy).to receive(:call).with(plan, :read).once.and_return(:native)
      expect(Coplan::Documents).to receive(:load_native!).at_least(:once).and_call_original
      get "/hampton/liveorder/q3/cart-roadmap"
      expect(response).to have_http_status(:ok)
      expect(Coplan::Current.document_processor).to be_nil
    end

    it "serves the plan at its canonical path" do
      get "/hampton/liveorder/q3/cart-roadmap"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("LiveOrder Cart Roadmap")
    end

    it "serves each ancestor of that path" do
      [
        "/hampton/liveorder/q3",
        "/hampton/liveorder",
        "/hampton",
        "/_/libraries"
      ].each do |path|
        get path
        expect(response).to have_http_status(:ok), "expected #{path} to be a real page"
      end
    end

    it "404s a path that names nothing" do
      get "/hampton/liveorder/nope"
      expect(response).to have_http_status(:not_found)

      get "/nobody"
      expect(response).to have_http_status(:not_found)
    end

    it "does not treat a dotted slug tail as a format" do
      versioned = create(:plan, :published, created_by_user: author, title: "Pricing v1.2")
      place(versioned, folder)

      get "/hampton/liveorder/#{versioned.slug}"

      expect(response).to have_http_status(:ok)
      expect(versioned.slug).to eq("pricing-v1-2")
    end

    it "directs an authenticated non-browser client to the API instructions" do
      get "/hampton/liveorder/q3/cart-roadmap", headers: {
        "Accept" => "text/markdown",
        "User-Agent" => "curl/8.11.0"
      }

      expect(response).to have_http_status(:unauthorized)
      expect(response.media_type).to eq("text/markdown")
      expect(response.body).to include("# Coplan API")
      expect(response.body).to include("/agent-instructions")
    end
  end

  describe "the owner's own library" do
    let!(:folder) { create(:folder, name: "Team EBT", created_by_user: author) }

    before { sign_in_as(author) }

    it "renders the editable workspace at the browsable path" do
      get "/hampton/team-ebt"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Team EBT")
    end
  end

  # Legacy edit links land on the document's inline editor.
  describe "a document's sub-pages" do
    let!(:folder) { create(:folder, name: "LiveOrder", created_by_user: author) }
    let!(:plan) do
      create(:plan, :published, created_by_user: author, title: "Cart Roadmap")
        .tap { |p| place(p, folder) }
    end

    before { sign_in_as(author) }

    it "redirects the old editor URL to inline editing" do
      get "/hampton/liveorder/cart-roadmap/edit"

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to end_with("/hampton/liveorder/cart-roadmap?edit=1")
    end

    it "serves the history page" do
      get "/hampton/liveorder/cart-roadmap/history"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("history-split")
      expect(response.body).to include(">v1<")
    end

    it "serves one revision, addressed by its number" do
      revise(plan, "Second draft.")

      get "/hampton/liveorder/cart-roadmap/history/2"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Second draft.")
    end

    it "serves a revision's diff as a bare fragment for the history frame" do
      revise(plan, "Second draft.")

      get "/hampton/liveorder/cart-roadmap/history/2/diff"

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("<html")
    end

    it "404s a revision that never happened" do
      get "/hampton/liveorder/cart-roadmap/history/99"

      expect(response).to have_http_status(:not_found)
    end

    # The tail only names a sub-page when it hangs off a document. A plan
    # actually called "Edit" owns that segment, and the path has to come
    # back together to find it.
    #
    # Asserted through rel=canonical rather than the title: the folder
    # listing this used to fall back to *also* contains the word "Edit",
    # so "the page mentions it" can't tell the two apart.
    it "reads the tail as a document slug when it names one" do
      edit = create(:plan, :published, created_by_user: author, title: "Edit")
      place(edit, folder)
      revise(edit, "Ships Thursday.")
      expect(edit.reload.slug).to eq("edit")

      get "/hampton/liveorder/edit"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(
        %(<link rel="canonical" href="http://www.example.com/hampton/liveorder/edit">)
      )
      expect(response.body).to include("Ships Thursday.")
    end

    # A sub-page of a moved document is still a sub-page. Dropping the tail
    # on the way through the 301 would answer "take me to the editor" with
    # the document — a silent demotion of what was asked for.
    it "carries the sub-page through a stale path's 301" do
      folder.update!(name: "Orders")

      get "/hampton/liveorder/cart-roadmap/edit"

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to end_with("/hampton/orders/cart-roadmap/edit")
    end

    it "carries a revision's diff through a stale path's 301" do
      folder.update!(name: "Orders")

      get "/hampton/liveorder/cart-roadmap/history/2/diff"

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to end_with("/hampton/orders/cart-roadmap/history/2/diff")
    end

    it "404s a sub-page of nothing" do
      get "/hampton/liveorder/nope/history"

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "a document's Markdown source" do
    let!(:folder) { create(:folder, name: "LiveOrder", created_by_user: author) }
    let!(:plan) do
      create(:plan, :published, created_by_user: author, title: "Cart Roadmap")
        .tap do |created_plan|
          place(created_plan, folder)
          revise(created_plan, "# Delivery\n\nShip the **new cart**.")
        end
    end

    before { sign_in_as(viewer) }

    it "serves the current raw Markdown at the readable URL with .md appended" do
      get "/hampton/liveorder/cart-roadmap.md"

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/markdown")
      expect(response.body).to eq("# Delivery\n\nShip the **new cart**.")
    end

    it "redirects a stale Markdown URL to the current readable URL" do
      folder.update!(name: "Orders")

      get "/hampton/liveorder/cart-roadmap.md"

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to end_with("/hampton/orders/cart-roadmap.md")
    end

    it "does not expose folders or unknown paths as Markdown documents" do
      get "/hampton/liveorder.md"
      expect(response).to have_http_status(:not_found)

      get "/hampton/liveorder/missing.md"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "stale paths" do
    before { sign_in_as(viewer) }

    it "301s to the new path after a folder is renamed" do
      folder = create(:folder, name: "LiveOrder", created_by_user: author)
      plan = create(:plan, :published, created_by_user: author, title: "Cart Roadmap")
      place(plan, folder)

      folder.update!(name: "Live Order Platform")

      get "/hampton/liveorder/cart-roadmap"

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to end_with("/hampton/live-order-platform/cart-roadmap")
    end

    it "301s a whole renamed subtree with one alias" do
      folder = create(:folder, name: "LiveOrder", created_by_user: author)
      nested = create(:folder, name: "Q3", parent: folder, created_by_user: author)
      plan = create(:plan, :published, created_by_user: author, title: "Cart Roadmap")
      place(plan, nested)

      expect { folder.update!(name: "Orders") }
        .to change(Coplan::UrlAlias, :count).by(1)

      get "/hampton/liveorder/q3/cart-roadmap"

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to end_with("/hampton/orders/q3/cart-roadmap")
    end

    it "301s to the new path after a published plan is retitled" do
      plan = create(:plan, :published, created_by_user: author, title: "Cart Roadmap")

      retitle_plan(plan, "Basket Roadmap")

      get "/hampton/cart-roadmap"

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to end_with("/hampton/basket-roadmap")
    end

    it "preserves a discussion target when its document is renamed and moved" do
      plan = create(:plan, :published, created_by_user: author, title: "Cart Roadmap")
      thread = create(:comment_thread, plan: plan)
      old_path = plan_page_path(plan, thread: thread.id)
      folder = create(:folder, name: "LiveOrder", created_by_user: author)
      retitle_plan(plan, "Basket Roadmap")
      place(plan, folder)

      get old_path

      expect(response).to redirect_to(plan_page_path(plan, thread: thread.id))
      follow_redirect!
      expect(response).to have_http_status(:ok)
    end

    it "keeps shared private links working through retitles, filing, and unfiling" do
      plan = create(:plan, :draft, created_by_user: author, title: "Cart Roadmap")
      folder = create(:folder, name: "LiveOrder", created_by_user: author)
      old_paths = [ "/#{plan.url_path}" ]
      retitle_plan(plan, "Basket Roadmap")
      old_paths << "/#{plan.url_path}"
      place(plan, folder)

      old_paths.each do |path|
        get path
        expect(response).to redirect_to("/hampton/liveorder/basket-roadmap")
        expect(response).to have_http_status(:moved_permanently)
        follow_redirect!
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Basket Roadmap")
      end

      get "#{old_paths.first}.md"
      expect(response).to redirect_to("/hampton/liveorder/basket-roadmap.md")
      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(response.body).to eq(plan.current_content)

      place(plan, nil)
      get "/hampton/liveorder/basket-roadmap"
      expect(response).to redirect_to("/hampton/basket-roadmap")
      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(plan.reload).to be_draft
    end

    it "does not redirect the old URL when an archived document is retitled" do
      plan = create(:plan, :archived, created_by_user: author, title: "Cart Roadmap")
      retitle_plan(plan, "Basket Roadmap")

      get "/hampton/cart-roadmap"
      expect(response).to have_http_status(:not_found)
      get "/hampton/basket-roadmap"
      expect(response).to have_http_status(:ok)
    end

    it "301s after a library handle is renamed" do
      plan = create(:plan, :published, created_by_user: author, title: "Cart Roadmap")
      author.library.update!(handle: "hampton-lc")

      get "/hampton/cart-roadmap"

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to end_with("/hampton-lc/cart-roadmap")
      expect(plan.reload.url_path).to eq("hampton-lc/cart-roadmap")
    end

    # The renamed thing's own address, not just the ones beneath it. A
    # prefix alias has to match the whole path as well as its ancestors, or
    # a rename fixes every link into a folder except the link to the folder.
    it "301s the renamed folder's own path" do
      folder = create(:folder, name: "LiveOrder", created_by_user: author)

      folder.update!(name: "Orders")

      get "/hampton/liveorder"

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to end_with("/hampton/orders")
    end

    it "301s the renamed library's own root" do
      author.library.update!(handle: "hampton-lc")

      get "/hampton"

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to end_with("/hampton-lc")
    end
  end

  describe "legacy URLs" do
    before { sign_in_as(viewer) }

    it "301s an id-based library link to the browsable path" do
      get "/libraries/#{author.library.id}"

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to end_with("/hampton")
    end

    it "301s an id-based folder link to the browsable path" do
      folder = create(:folder, name: "Team EBT", created_by_user: author)

      get "/libraries/#{author.library.id}?folder=#{folder.id}"

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to end_with("/hampton/team-ebt")
    end

    # /plans/<uuid> is the old name for the page, not a redirect-of-the-day:
    # 301 so the address bar — and everything copied out of it — converges
    # on the readable form.
    describe "/plans/<uuid>" do
      let!(:plan) { create(:plan, :published, created_by_user: author, title: "Cart Roadmap") }

      it "301s onto the document's readable address" do
        get "/plans/#{plan.id}"

        expect(response).to have_http_status(:moved_permanently)
        expect(response.headers["Location"]).to end_with("/hampton/cart-roadmap")
      end

      it "carries the query string over" do
        get "/plans/#{plan.id}?thread=abc123"

        expect(response.headers["Location"]).to end_with("/hampton/cart-roadmap?thread=abc123")
      end

      it "still names the readable URL as canonical when it does render" do
        get "/hampton/cart-roadmap"

        expect(response.body).to include(
          %(<link rel="canonical" href="http://www.example.com/hampton/cart-roadmap">)
        )
      end

      # A Turbo Frame fetch and a non-HTML caller asked for this exact URL
      # and want a response, not a hop.
      it "does not bounce a Turbo Frame fetch" do
        get "/plans/#{plan.id}", headers: { "Turbo-Frame" => "plan-content" }

        expect(response).to have_http_status(:ok)
      end

      # There is no "no readable address yet" case to fall back to: the
      # column is NOT NULL, so every plan has one and the legacy form
      # always converges.
      it "cannot leave a plan without a slug to converge on" do
        expect { plan.update_columns(slug: nil) }
          .to raise_error(ActiveRecord::NotNullViolation)
      end
    end
  end

  describe "drafts" do
    before { sign_in_as(viewer) }

    # Drafts are unlisted, not locked (PlanPolicy#show?), so a readable URL
    # doesn't change who can reach one — access was never URL secrecy. What
    # a draft withholds is discovery, and that stays with Plan.visible_to.
    it "is readable by direct path but stays out of the library listing" do
      plan = create(:plan, :draft, created_by_user: author, title: "Secret Roadmap")
      expect(plan.reload.slug).to eq("secret-roadmap")

      get "/hampton/secret-roadmap"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Secret Roadmap")

      get "/hampton"
      expect(response.body).not_to include("Secret Roadmap")
    end
  end
end
