require "rails_helper"

RSpec.describe "Search (COPLAN-21)", type: :request do
  # InnoDB FULLTEXT writes are invisible to MATCH … AGAINST inside the same
  # transaction (the FTS index keeps its own visibility tracking). Run these
  # request specs without transactional fixtures and TRUNCATE between examples
  # so the FULLTEXT index actually picks up our seed rows.
  self.use_transactional_tests = false

  after do
    truncate_plan_tables
  end

  let!(:alice) { create(:coplan_user, name: "Alice Searcher") }
  let!(:bob)   { create(:coplan_user, name: "Bob Other") }

  let!(:alice_published) do
    create(:plan, :considering, created_by_user: alice, title: "Quarterly Sitewide Roadmap")
  end

  let!(:bob_published) do
    create(:plan, :considering, created_by_user: bob, title: "Search Infrastructure RFC")
  end

  let!(:alice_brainstorm) do
    create(:plan, :brainstorm, created_by_user: alice, title: "Personal Brainstorm Memo")
  end

  describe "GET /search" do
    context "signed-in" do
      before { sign_in_as(alice) }

      it "returns a full-page result list when no frame param is given" do
        get search_path, params: { q: "roadmap" }
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Quarterly Sitewide Roadmap")
        # Full-page route uses its own frame id to avoid colliding with the
        # layout-rendered modal frame.
        expect(response.body).to match(/<turbo-frame id="search-page-results"/)
      end

      it "returns only the results partial when frame=results" do
        get search_path, params: { q: "roadmap", frame: "results" }
        expect(response).to have_http_status(:ok)
        expect(response.body).to match(/<turbo-frame id="search-results"/)
        expect(response.body).not_to include("<html") # layout suppressed
        expect(response.body).to include("Quarterly Sitewide Roadmap")
      end

      it "searches only the viewer's readable favorites when scoped to favorites" do
        archived = create(:plan, :considering, created_by_user: bob,
          title: "Archived Coordination Roadmap", archived_at: 1.day.ago)
        unlisted = create(:plan, :brainstorm, created_by_user: bob, title: "Unlisted Coordination Roadmap")
        [ archived, unlisted ].each { |plan| alice.plan_favorites.create!(plan: plan, last_viewed_at: Time.current) }
        bob.plan_favorites.create!(plan: alice_published, last_viewed_at: Time.current)

        get search_path, params: { q: "roadmap", scope: "favorites", frame: "results" }
        expect(response).to have_http_status(:ok)
        expect(response.headers["Cache-Control"]).to include("no-store")
        results = response.parsed_body.css("#search-results-listbox[data-search-scope='favorites'] .search-modal__result--plan")
        expect(results.map { |result| result["href"] }).to contain_exactly(plan_page_path(archived), plan_page_path(unlisted))
        expect(results.map(&:text)).to all(include(bob.name))

        allow_any_instance_of(Coplan::PlanPolicy).to receive(:show?).and_return(false)
        get search_path, params: { q: "roadmap", scope: "favorites" }
        expect(response.parsed_body.at_css("h1").text).to eq("Search favorites")
        expect(response.parsed_body.css("#search-page-results .search-modal__result--plan")).to be_empty
      end

      it "returns authorized link choices without recording a search or navigating" do
        expect {
          get search_path, params: { q: "roadmap", frame: "links" }
        }.not_to change(Coplan::SearchQuery, :count)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Quarterly Sitewide Roadmap", "data-link-href", "coplan--comment-form#selectLink")
        expect(response.body).not_to include("<html")
        create(:plan, :brainstorm, created_by_user: bob, title: "Hidden Private Roadmap")
        get search_path, params: { q: "roadmap", frame: "links" }
        expect(response.body).not_to include("Hidden Private Roadmap")
      end

      it "logs explicit navigations to recent searches" do
        expect {
          get search_path, params: { q: "roadmap" }
        }.to change { Coplan::SearchQuery.where(user: alice).count }.by(1)
      end

      it "does NOT log typeahead requests (frame=results) to recent searches" do
        # Otherwise typing 'roadmap' would log r, ro, roa, … and evict the
        # user's real recent searches.
        expect {
          get search_path, params: { q: "r",   frame: "results" }
          get search_path, params: { q: "ro",  frame: "results" }
          get search_path, params: { q: "roa", frame: "results" }
        }.not_to change { Coplan::SearchQuery.where(user: alice).count }
      end

      it "includes the signed-in user's own brainstorm plans in results" do
        get search_path, params: { q: "brainstorm" }
        expect(response.body).to include("Personal Brainstorm Memo")
      end

      it "renders 'no results' messaging when nothing matches" do
        get search_path, params: { q: "noplanmatcheszzz" }
        expect(response.body).to include("Nothing matches")
      end

      it "links People results to libraries, creating them on demand" do
        sam = create(:coplan_user, name: "Searchable Sam", username: "sam.s", title: "Designer")
        expect(Coplan::Library.where(owner: sam)).not_to exist

        get search_path, params: { q: "searchable" }
        expect(response.body).to include("Searchable Sam")
        expect(response.body).to include(%(href="/sam-s"))
        expect(response.body).to include("Designer")
        expect(Coplan::Library.where(owner: sam)).to exist
      end

      it "renders 'Type to search' when query is blank" do
        get search_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Type to search")
      end

      it "uses English by default even when the browser asks for a preview locale" do
        get search_path, headers: { "Accept-Language" => "es" }
        expect(response.headers["Content-Language"]).to eq("en")
        expect(response.headers["Vary"].to_s).not_to include("Accept-Language")
        expect(response.body).to include("Type to search")
      end

      context "when the host enables Spanish" do
        before do
          allow(Coplan.configuration).to receive(:ui_locales).and_return(%i[en es])
        end

        it "localizes the page and frame without changing authored plan titles or leaking the locale" do
          headers = { "Accept-Language" => "es-MX, en;q=0.8" }
          get search_path, headers: headers
          expect(response.headers["Content-Language"]).to eq("es")
          expect(response.headers["Vary"]).to include("Accept-Language")
          expect(response.body).to include('<html lang="es"', "Buscar planes y personas", "Buscando…")

          get search_path, params: { q: "roadmap", frame: "results" },
            headers: headers.merge("Turbo-Frame" => "search-results")
          expect(response.headers["Content-Language"]).to eq("es")
          expect(response.body).to include("1 resultado disponible.", alice_published.title)
          expect(I18n.locale).to eq(:en)

          get search_path
          expect(response.headers["Vary"]).to include("Accept-Language")
          expect(response.body).to include('<html lang="en"', "Search plans and people")
        end

        it "escapes the query interpolated into an empty result and page title" do
          query = '<img src=x onerror=alert(1)>'
          get search_path, params: { q: query }, headers: { "Accept-Language" => "es" }

          document = Nokogiri::HTML(response.body)
          expect(document.at_css("title").text).to eq("Buscar: #{query}")
          expect(document.at_css("#search-page-results [data-search-summary]").text).to eq("No hay coincidencias para «#{query}».")
          expect(document.at_css("img[onerror]")).to be_nil
        end

        it "uses the configured default when no browser language matches" do
          allow(Coplan.configuration).to receive(:ui_default_locale).and_return(:es)
          get search_path, headers: { "Accept-Language" => "fr" }
          expect(response.headers["Content-Language"]).to eq("es")
        end
      end
    end

    context "signed-out" do
      it "redirects anonymous visitors to sign-in instead of leaking plan data" do
        get search_path, params: { q: "roadmap" }
        expect(response).to redirect_to("/sign_in")
      end

      it "does not persist a SearchQuery row" do
        expect {
          get search_path, params: { q: "roadmap" }
        }.not_to change { Coplan::SearchQuery.count }
      end
    end
  end

  describe "header search bar in the layout" do
    it "is hidden from signed-out users" do
      get root_path
      expect(response.body).not_to include('class="site-nav__search"')
      expect(response.body).not_to include('id="search-modal"')
      expect(response.body).not_to include('id="keyboard-shortcuts-modal"')
    end

    it "is visible to signed-in users" do
      sign_in_as(alice)
      # `/` redirects signed-in users who already have plans (alice does);
      # follow through to land on the actual plans index, which uses the
      # same layout we want to verify.
      get root_path
      follow_redirect! if response.redirect?
      expect(response.body).to include('class="site-nav__search"')
      expect(response.body.scan('id="search-modal"').size).to eq(1)
      expect(response.body.scan('id="keyboard-shortcuts-modal"').size).to eq(1)
    end

    it "renders localized help for the same shortcuts sent to the dispatcher" do
      allow(Coplan.configuration).to receive(:ui_locales).and_return(%i[en es])
      sign_in_as(alice)
      catalog = JSON.parse(Coplan::Engine.root.join("config/keyboard_shortcuts.json").read)

      %i[en es].each do |locale|
        get search_path, headers: { "Accept-Language" => locale.to_s }

        expect(response).to have_http_status(:ok)
        expect(response.headers["Content-Language"]).to eq(locale.to_s)
        document = response.parsed_body
        expect(JSON.parse(document.at_css("#coplan-shortcut-catalog").text)).to eq(catalog)
        help = document.at_css("#keyboard-shortcuts-modal")
        catalog.each do |id, scope|
          group = I18n.t("coplan.keyboard_shortcuts.groups.#{scope.fetch("group")}", locale: locale, raise: true)
          expect(help.text).to include(group)
          scope.fetch("bindings").each do |binding|
            description = I18n.t("coplan.keyboard_shortcuts.bindings.#{id}.#{binding.fetch("id")}", locale: locale, raise: true)
            expect(help.text).to include(description)
          end
        end
        expect(help.at_css('[aria-labelledby="shortcut-voice"]').text).to include(locale == :en ? "Ctrl+Space" : "Ctrl+Espacio")
      end
    end

    it "does not advertise a disabled voice shortcut" do
      alice.update!(voice_hotkey: "off")
      sign_in_as(alice)
      get search_path
      expect(response.body).not_to include('id="shortcut-voice"')
    end
  end
end
