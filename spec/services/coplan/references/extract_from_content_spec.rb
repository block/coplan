require "rails_helper"

RSpec.describe Coplan::References::ExtractFromContent do
  let(:user) { create(:coplan_user) }
  let(:plan) { create(:plan, created_by_user: user) }

  def update_content(plan, content)
    version = plan.current_plan_version
    set_version_fixture(version, content_markdown: content)
  end

  describe ".call" do
    it "assigns swapped generated keys in a single extraction" do
      update_content(plan, "[a]: https://example.com/one\n[b]: https://example.com/two")
      described_class.call(plan: plan)

      update_content(plan, "[b]: https://example.com/one\n[a]: https://example.com/two")
      described_class.call(plan: plan)

      expect(plan.references.find_by!(url: "https://example.com/one").key).to eq("b")
      expect(plan.references.find_by!(url: "https://example.com/two").key).to eq("a")
    end

    it "clears a generated key when the definition becomes an invalid label" do
      update_content(plan, "[report]: https://example.com/report")
      described_class.call(plan: plan)
      reference = plan.references.sole
      expect(reference.key).to eq("report")

      update_content(plan, "[^1]: https://example.com/report")
      2.times { described_class.call(plan: plan) }

      expect(plan.references.reload.sole.id).to eq(reference.id)
      expect(reference.reload.key).to be_nil
    end

    it "keeps footnote and punctuation-only definitions without invalid keys" do
      update_content(plan, "[^1]: https://example.com/note\n[!!!]: https://example.com/symbols\n")

      described_class.call(plan: plan)

      expect(plan.references.reload.pluck(:url)).to match_array([ "https://example.com/note", "https://example.com/symbols" ])
      expect(plan.references.pluck(:key)).to eq([ nil, nil ])
    end

    it "keeps every URL when generated keys collide, preserving explicit keys" do
      explicit = create(:reference, plan: plan, key: "auth-api", url: "https://example.com/explicit", source: "explicit")
      update_content(plan, "[auth.api]: https://example.com/one\n[auth-api]: https://example.com/two\n[a.b]: https://example.com/three\n[a-b]: https://example.com/four\n")

      2.times { described_class.call(plan: plan) }

      expect(plan.references.reload.count).to eq(5)
      expect(explicit.reload.key).to eq("auth-api")
      expect(plan.references.extracted.pluck(:key).compact).to eq([ "a-b" ])
    end

    it "bounds long extracted link titles without changing document content" do
      title = "界" * 300
      content = "[#{title}](https://example.com/inline)\n\n[report]: https://example.com/defined \"#{title}\"\n"
      update_content(plan, content)

      2.times { described_class.call(plan: plan) }

      expect(plan.references.reload.count).to eq(2)
      expect(plan.references.pluck(:title)).to eq([ "#{"界" * 254}…" ] * 2)
      expect(plan.reload.current_content).to eq(content)
    end

    it "extracts markdown links from content" do
      update_content(plan, "Check out [Rails](https://rubyonrails.org) for details.")
      described_class.call(plan: plan)

      expect(plan.references.count).to eq(1)
      ref = plan.references.first
      expect(ref.url).to eq("https://rubyonrails.org")
      expect(ref.title).to eq("Rails")
      expect(ref.reference_type).to eq("link")
      expect(ref.source).to eq("extracted")
    end

    it "uses the first fold-equivalent link definition without creating colliding reference keys" do
      update_content(plan, "[API][api] and [Street][STRASSE].\n\n[api]: https://example.com/first\n[API]: https://example.com/ignored\n[STRASSE]: https://example.com/street\n[straße]: https://example.com/ignored-street\n")
      described_class.call(plan: plan)
      expect(plan.references.reload.pluck(:url)).to match_array([ "https://example.com/first", "https://example.com/street" ])
      expect(plan.references.pluck(:key)).to match_array([ "api", "strasse" ])
    end

    it "keeps iframe URLs out of references while extracting normal citations" do
      source = '::: {.iframe src="https://embed.example.com/view?a=1&amp;b=2" title="Report" /}' +
        "\n\nClaim.[^source]\n\n[^source]: [Study](https://example.com/study).\n"
      update_content(plan, source)
      described_class.call(plan: plan)
      expect(plan.references.reload.pluck(:url)).to eq([ 'https://example.com/study' ])
    end

    it "classifies GitHub repo URLs" do
      update_content(plan, "See [repo](https://github.com/org/my-repo) for code.")
      described_class.call(plan: plan)

      ref = plan.references.first
      expect(ref.reference_type).to eq("repository")
    end

    it "classifies GitHub PR URLs" do
      update_content(plan, "See [PR](https://github.com/org/repo/pull/123) for changes.")
      described_class.call(plan: plan)

      ref = plan.references.first
      expect(ref.reference_type).to eq("pull_request")
    end

    it "classifies Google Docs URLs" do
      update_content(plan, "See [doc](https://docs.google.com/document/d/abc123) for details.")
      described_class.call(plan: plan)

      ref = plan.references.first
      expect(ref.reference_type).to eq("document")
    end

    it "removes extracted references when links are removed from content" do
      update_content(plan, "See [Rails](https://rubyonrails.org) and [Ruby](https://ruby-lang.org).")
      described_class.call(plan: plan)
      expect(plan.references.count).to eq(2)

      update_content(plan, "See [Rails](https://rubyonrails.org) only.")
      described_class.call(plan: plan)
      expect(plan.references.count).to eq(1)
      expect(plan.references.first.url).to eq("https://rubyonrails.org")
    end

    it "does not remove explicit references" do
      create(:reference, plan: plan, url: "https://example.com", source: "explicit")
      update_content(plan, "No links here.")
      described_class.call(plan: plan)

      refs = plan.references.reload
      expect(refs.count).to eq(1)
      expect(refs.first.source).to eq("explicit")
    end

    it "does not overwrite explicit references with extracted ones" do
      create(:reference, plan: plan, url: "https://rubyonrails.org", source: "explicit", title: "My Title")
      update_content(plan, "See [Rails](https://rubyonrails.org).")
      described_class.call(plan: plan)

      ref = plan.references.find_by(url: "https://rubyonrails.org")
      expect(ref.source).to eq("explicit")
      expect(ref.title).to eq("My Title")
    end

    it "is idempotent" do
      update_content(plan, "See [Rails](https://rubyonrails.org).")
      described_class.call(plan: plan)
      described_class.call(plan: plan)

      expect(plan.references.count).to eq(1)
    end

    it "handles empty content" do
      set_version_fixture(plan.current_plan_version, content_markdown: "")
      described_class.call(plan: plan)
      expect(plan.references.count).to eq(0)
    end

    it "sets target_plan_id for plan references" do
      target_plan = create(:plan, created_by_user: user)
      update_content(plan, "See [other plan](https://coplan.example.com/plans/#{target_plan.id}).")
      described_class.call(plan: plan)

      ref = plan.references.first
      expect(ref.reference_type).to eq("plan")
      expect(ref.target_plan_id).to eq(target_plan.id)
    end

    it "does not set target_plan_id for self-references" do
      update_content(plan, "See [this plan](https://coplan.example.com/plans/#{plan.id}).")
      described_class.call(plan: plan)

      ref = plan.references.first
      expect(ref.target_plan_id).to be_nil
    end

    it "extracts bare URLs" do
      update_content(plan, "Visit https://example.com for more info.")
      described_class.call(plan: plan)

      expect(plan.references.count).to eq(1)
      expect(plan.references.first.url).to eq("https://example.com")
    end

    it "extracts URLs longer than a database string" do
      url = "https://example.com/?query=#{"x" * 500}"
      update_content(plan, "Visit [the report](#{url}) for more info.")

      expect { described_class.call(plan: plan) }.to change(plan.references, :count).by(1)
      expect(plan.references.first.url).to eq(url)
    end

    describe "concurrent manual references" do
      %w[kept removed released].each do |case_name|
        it "preserves a #{case_name} reference promoted during URL resolution" do
          reference = create(:reference, plan: plan, source: "extracted", key: "old", title: "Old", url: "https://example.com/one")
          content = case case_name
          when "kept" then '[old]: https://example.com/one "Automatic"'
          when "removed" then "See https://example.com/two"
          when "released" then '[new]: https://example.com/one "Automatic"'
          end
          allow(Coplan::Reference).to receive(:resolve_links).and_wrap_original do |method, *args, **kwargs|
            Coplan::Reference.find(reference.id).update!(source: "explicit", key: "manual", title: "Manual")
            method.call(*args, **kwargs)
          end

          described_class.call(plan: plan, content: content)

          expect(reference.reload).to have_attributes(source: "explicit", key: "manual", title: "Manual")
        end
      end

      it "preserves a manual reference created for a URL during resolution" do
        plan
        allow(Coplan::Reference).to receive(:resolve_links).and_wrap_original do |method, *args, **kwargs|
          create(:reference, plan: plan, source: "explicit", title: "Manual", url: "https://example.com/new")
          method.call(*args, **kwargs)
        end

        described_class.call(plan: plan, content: "[Automatic](https://example.com/new)")

        expect(plan.references.reload.sole).to have_attributes(source: "explicit", title: "Manual")
      end

      it "leaves a newly claimed manual key with its owner" do
        plan
        allow(Coplan::Reference).to receive(:resolve_links).and_wrap_original do |method, *args, **kwargs|
          create(:reference, plan: plan, source: "explicit", key: "shared", url: "https://example.com/manual")
          method.call(*args, **kwargs)
        end

        described_class.call(plan: plan, content: "[shared]: https://example.com/extracted")

        expect(plan.references.find_by!(url: "https://example.com/manual")).to have_attributes(source: "explicit", key: "shared")
        expect(plan.references.find_by!(url: "https://example.com/extracted").key).to be_nil
      end
    end

    it "retries a duplicate insert in a savepoint without losing surrounding writes" do
      plan
      attempts = 0
      allow(Coplan::Reference).to receive(:insert_all!).and_wrap_original do |method, rows|
        attempts += 1
        # Execute a real unique-index violation so PostgreSQL's aborted
        # transaction state must be cleared before retrying.
        method.call(attempts == 1 ? rows + [ rows.first ] : rows)
      end

      Coplan::Reference.transaction do
        manual = create(:reference, plan: plan, source: "explicit", title: "Manual", url: "https://example.com/manual")
        described_class.call(plan: plan, content: "[One](https://example.com/one) [Two](https://example.com/two)")
        expect(manual.reload.title).to eq("Manual")
      end

      expect(attempts).to eq(2)
      expect(plan.references.reload.pluck(:url)).to match_array(%w[https://example.com/manual https://example.com/one https://example.com/two])
    end

    describe "writing only what changed" do
      def statements
        sql = []
        counter = ->(*, payload) { sql << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached] }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
        sql
      end

      def extract(content)
        update_content(plan, content)
        statements { described_class.call(plan: plan) }
      end

      it "adds, updates and removes only the references that changed" do
        extract("[Alpha](https://example.com/a) [Beta](https://example.com/b) [Gamma](https://example.com/c)")
        before = plan.references.index_by(&:url)

        travel 1.minute do
          extract("[Alpha v2](https://example.com/a) [Gamma](https://example.com/c) [Delta](https://example.com/d)")
        end

        after = plan.references.reload.index_by(&:url)
        expect(after.keys).to match_array(%w[https://example.com/a https://example.com/c https://example.com/d])
        expect(after["https://example.com/a"]).to have_attributes(id: before["https://example.com/a"].id, title: "Alpha v2")
        expect(after["https://example.com/a"].updated_at).to be > before["https://example.com/a"].updated_at
        expect(after["https://example.com/c"].attributes).to eq(before["https://example.com/c"].attributes)
        expect(after["https://example.com/d"]).to have_attributes(title: "Delta", source: "extracted", reference_type: "link", key: nil)
      end

      it "writes nothing when no reference changed" do
        content = "[Alpha](https://example.com/a)\n\n[spec]: https://example.com/spec \"Spec\"\n"
        extract(content)
        before = plan.references.map(&:attributes)

        sql = travel(1.minute) { extract(content) }

        expect(sql.grep(/\A\s*(INSERT|UPDATE|DELETE|SAVEPOINT|BEGIN)/i)).to be_empty
        expect(plan.references.reload.map(&:attributes)).to match_array(before)
      end

      it "creates references with distinct timestamps in document order" do
        urls = Array.new(5) { |index| "https://example.com/#{index}" }
        extract(urls.map { |url| "See #{url}" }.join("\n\n"))

        expect(plan.references.order(created_at: :desc).pluck(:url)).to eq(urls.reverse)
        expect(plan.references.distinct.count(:created_at)).to eq(5)
      end

      it "keeps a reference's title when a later mention has none" do
        extract("[Alpha](https://example.com/a)")
        extract("See https://example.com/a")

        expect(plan.references.sole.title).to eq("Alpha")
      end

      it "gives a removed reference's key to the URL that now uses it" do
        extract("[spec]: https://example.com/one")
        extract("[spec]: https://example.com/two")

        expect(plan.references.reload.sole).to have_attributes(url: "https://example.com/two", key: "spec")
      end

      it "promotes a link to a plan reference once the document it names exists" do
        url = "https://coplan.example.com/#{user.library.handle}/later-design"
        extract("See [later](#{url}).")
        expect(plan.references.sole).to have_attributes(reference_type: "link", target_plan_id: nil)

        target = create(:plan, :published, created_by_user: user, title: "Later Design")
        expect(target.reload.url_path).to eq("#{user.library.handle}/later-design")
        extract("See [later](#{url}).")

        expect(plan.references.sole).to have_attributes(reference_type: "plan", target_plan_id: target.id)
      end

      it "leaves explicit references alone while extracted ones change around them" do
        explicit = create(:reference, plan: plan, url: "https://example.com/manual", source: "explicit", key: "manual", title: "Manual")
        extract("[manual]: https://example.com/manual \"Renamed\"\n[other]: https://example.com/other\n")
        extract("[manual]: https://example.com/elsewhere\n")

        expect(explicit.reload).to have_attributes(source: "explicit", key: "manual", title: "Manual")
        expect(plan.references.extracted.pluck(:url, :key)).to eq([ [ "https://example.com/elsewhere", nil ] ])
      end

      it "uses the same number of queries for five references as for two hundred" do
        folder = create(:folder, name: "Designs", created_by_user: user)
        targets = Array.new(25) do |index|
          create(:plan, :published, created_by_user: user, title: "Target #{index}").tap do |target|
            Coplan::Plans::Place.call(plan: target, folder: folder, actor: user)
          end.reload
        end
        links = ->(external, readable, by_id) do
          [
            *Array.new(external) { |index| "[Site #{index}](https://example.com/#{index})" },
            *targets.first(readable).map { |target| "[#{target.title}](https://coplan.example.com/#{target.url_path})" },
            *targets.first(by_id).map { |target| "[id](https://coplan.example.com/plans/#{target.id})" }
          ].join("\n\n")
        end
        small = links.call(2, 2, 1)
        large = links.call(150, 25, 25)

        counts = [ small, large ].map do |content|
          plan.references.delete_all
          created = extract(content).size
          unchanged = extract(content).size
          retitled = extract(content.sub("[Site 0]", "[Site zero]")).size
          [ plan.references.count, created, unchanged, retitled ]
        end

        expect(counts.map(&:first)).to eq([ 5, 200 ])
        expect(counts.first.drop(1)).to eq(counts.last.drop(1))
        expect(plan.references.where(reference_type: "plan").distinct.count(:target_plan_id)).to eq(25)
      end
    end
  end
end
