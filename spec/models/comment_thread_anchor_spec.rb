require "rails_helper"

RSpec.describe Coplan::CommentThread, "anchor tracking" do
  let(:user) { create(:coplan_user) }
  let(:content) { "# My Plan\n\nFirst section.\n\n## Goals\n\nWe should use unit tests.\n\n## Timeline\n\nQ1 2026." }
  let(:plan) do
    plan = Coplan::Plan.create!(title: "Test", created_by_user: user)
    version = Coplan::PlanVersion.create!(
      plan: plan, revision: 1,
      content_markdown: content, actor_type: "human", actor_id: user.id
    )
    plan.update!(current_plan_version: version, current_revision: 1)
    plan
  end

  describe "rendered_anchor_text" do
    let(:content) do
      "Read the `deadline` field.\n\nRead the `deadline` field.\n\n" \
        "| Name | Policy |\n| --- | --- |\n| Example | **Available** |\n\n" \
        "Literal syntax: `` `deadline` ``.\n\n<!-- hidden -->\n"
    end

    def source_thread(anchor, occurrence: 1)
      plan.comment_threads.create!(plan_version: plan.current_plan_version,
        created_by_user: user, anchor_text: anchor, anchor_occurrence: occurrence)
    end

    it "projects source formatting while preserving the stored quote and occurrence" do
      thread = source_thread("Read the `deadline` field.", occurrence: 2)
      expect(thread.rendered_anchor_text).to eq("Read the deadline field.")
      expect(thread.anchor_occurrence_index).to eq(1)
      expect(thread.anchor_text).to eq("Read the `deadline` field.")
      expect(content[thread.anchor_start...thread.anchor_end]).to eq(thread.anchor_text)
    end

    it "projects a table row using the surrounding document grammar" do
      expect(source_thread("| Example | **Available** |").rendered_anchor_text).to eq("Example Available")
    end

    it "preserves literal Markdown characters rendered inside code" do
      expect(source_thread("`` `deadline` ``").rendered_anchor_text).to eq("`deadline`")
    end

    it "keeps the original quote when the extractor has no mapped text" do
      thread = source_thread("<!-- hidden -->")
      expect(thread.rendered_anchor_text).to eq("<!-- hidden -->")
      expect(thread.anchor_occurrence_index).to be_nil
    end
  end

  describe "anchor_must_resolve on create" do
    # A thread whose anchor never resolved renders nowhere: no highlight,
    # no popover, no path to it from the page. Refused at the door rather
    # than created invisible.
    it "refuses a thread whose anchor resolves nowhere" do
      expect {
        plan.comment_threads.create!(
          plan_version: plan.current_plan_version,
          created_by_user: user, anchor_text: "text the plan never says"
        )
      }.to raise_error(ActiveRecord::RecordInvalid, /nowhere to appear/)
    end

    it "refuses an occurrence beyond the ones that exist" do
      expect {
        plan.comment_threads.create!(
          plan_version: plan.current_plan_version,
          created_by_user: user, anchor_text: "unit tests", anchor_occurrence: 3
        )
      }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "allows a thread with no anchor at all" do
      thread = plan.comment_threads.create!(
        plan_version: plan.current_plan_version, created_by_user: user
      )
      expect(thread).to be_persisted
    end

    # Content drift after creation is the out_of_date flow, not a validity
    # problem — an old thread must stay updatable.
    it "does not re-litigate the anchor on update" do
      thread = plan.comment_threads.create!(
        plan_version: plan.current_plan_version,
        created_by_user: user, anchor_text: "unit tests"
      )
      thread.update_columns(anchor_text: "text no longer in the plan", anchor_start: nil, anchor_end: nil)

      expect(thread.reload.update(status: "resolved")).to be true
    end
  end

  describe "resolve_anchor_position on create" do
    context "with mixed line endings around component and presentation regions" do
      let(:content) do
        "Résumé\r\n\r\n::: {.component}\r\n\r\nroot.textContent = 'café';\n\n:::\r\n\r\n" \
          "::: {.presentation}\n\n# Slide\r\n\r\n:::\r\n\r\nThe **payment** succeeded."
      end

      it "anchors a browser selection at its original character offsets" do
        thread = create(:comment_thread, plan:, created_by_user: user,
          anchor_from_rendered_text: true, anchor_text: "payment succeeded")
        thread.reload
        expect(content[thread.anchor_start...thread.anchor_end]).to eq("payment** succeeded")
      end
    end

    it "resolves anchor_text to character positions" do
      thread = plan.comment_threads.create!(
        plan_version: plan.current_plan_version,
        created_by_user: user, anchor_text: "unit tests"
      )
      expect(thread.anchor_start).to be_present
      expect(thread.anchor_end).to be_present
      expect(thread.anchor_revision).to eq(1)
      expect(content[thread.anchor_start...thread.anchor_end]).to eq("unit tests")
    end

    # Helper: create a plan with the given markdown, then create a thread
    # anchored to `dom_text` (what the browser selection returns). Asserts
    # that the resolved raw range matches `expected_raw`.
    def assert_anchor_resolves(markdown, dom_text, expected_raw, occurrence: nil)
      p = Coplan::Plan.create!(title: "Test", created_by_user: user)
      v = Coplan::PlanVersion.create!(
        plan: p, revision: 1,
        content_markdown: markdown, actor_type: "human", actor_id: user.id
      )
      p.update!(current_plan_version: v, current_revision: 1)

      attrs = {
        plan_version: p.current_plan_version,
        created_by_user: user,
        anchor_text: dom_text
      }
      attrs[:anchor_occurrence] = occurrence if occurrence

      thread = p.comment_threads.create!(**attrs)
      expect(thread.anchor_start).to be_present, "anchor_start should be set for #{dom_text.inspect}"
      expect(thread.anchor_end).to be_present
      matched = markdown[thread.anchor_start...thread.anchor_end]
      expect(matched).to eq(expected_raw),
        "Expected raw range to be #{expected_raw.inspect}, got #{matched.inspect}"
      thread
    end

    context "when anchor text sits next to math" do
      let(:math_markdown) { "The relation $E = mc^2$ links mass and energy.\n\n```math\nx^2\n```\n\nCosts $5 and $10 stay text.\n" }

      it "treats math as atomic, so a selection across it spans the formula's source" do
        assert_anchor_resolves(math_markdown, "relation links", "relation $E = mc^2$ links")
      end

      it "anchors on the text beside math" do
        assert_anchor_resolves(math_markdown, "links mass", "links mass")
        assert_anchor_resolves("Before $$\na^2\n$$ after words.", "after words", "after words")
      end

      it "keeps currency dollars anchorable as text" do
        assert_anchor_resolves(math_markdown, "Costs $5 and $10", "Costs $5 and $10")
      end

      it "leaves math out of the extracted text, matching the browser's anchor text model" do
        stripped, pos_map = Coplan::CommentThread.strip_markdown(math_markdown)

        expect(stripped).to eq("The relation  links mass and energy.\nCosts $5 and $10 stay text.")
        expect(stripped).not_to include("mc^2")
        stripped.each_char.with_index do |char, i|
          expect(math_markdown[pos_map[i]]).to eq(char) unless pos_map[i] == -1
        end
      end

      it "keeps a fence that only starts with math as ordinary code text" do
        stripped, _ = Coplan::CommentThread.strip_markdown("```math notes\nkept\n```\n\n```math\ndropped\n```\n")

        expect(stripped).to include("kept")
        expect(stripped).not_to include("dropped")
      end
    end

    context "when anchor text spans markdown formatting" do
      it "inline code (backticks)" do
        assert_anchor_resolves(
          "Hello `me` you should read this.",
          "Hello me you",
          "Hello `me` you"
        )
      end

      it "double backtick code spans" do
        assert_anchor_resolves(
          "Use ``code here`` please.",
          "Use code here please",
          "Use ``code here`` please"
        )
      end

      it "bold (**)" do
        assert_anchor_resolves(
          "Hello **world** today.",
          "Hello world today",
          "Hello **world** today"
        )
      end

      it "italic (*)" do
        assert_anchor_resolves(
          "Hello *world* today.",
          "Hello world today",
          "Hello *world* today"
        )
      end

      it "bold with underscores (__)" do
        assert_anchor_resolves(
          "Hello __world__ today.",
          "Hello world today",
          "Hello __world__ today"
        )
      end

      it "italic with underscores (_)" do
        assert_anchor_resolves(
          "Hello _world_ today.",
          "Hello world today",
          "Hello _world_ today"
        )
      end

      it "strikethrough (~~)" do
        assert_anchor_resolves(
          "Hello ~~old~~ new.",
          "Hello old new",
          "Hello ~~old~~ new"
        )
      end

      it "nested bold and italic" do
        assert_anchor_resolves(
          "Hello **bold _and_ italic** end.",
          "Hello bold and italic end",
          "Hello **bold _and_ italic** end"
        )
      end

      it "link text (strips [](url) syntax)" do
        assert_anchor_resolves(
          "See [the docs](http://example.com) for details.",
          "See the docs for details",
          "See [the docs](http://example.com) for details"
        )
      end

      it "table cell text" do
        md = "# Plan\n\n| Name | Status |\n|------|--------|\n| Alpha | Done |"
        assert_anchor_resolves(md, "Alpha", "Alpha")
      end

      it "text spanning multiple table cells (spaces)" do
        md = "| Phase | Engineers | Duration |\n|-------|-----------|----------|\n| Phase 1 | 15 | 3 months |"
        # Raw range spans from first cell text through last, including pipe delimiters.
        assert_anchor_resolves(md, "Phase 1 15 3 months", "Phase 1 | 15 | 3 months")
      end

      it "text spanning multiple table cells (tabs from browser selection)" do
        md = "| Phase | Engineers | Duration |\n|-------|-----------|----------|\n| Phase 1 | 15 | 3 months |"
        # Browser selection.toString() uses tabs between cells;
        # the server normalizes tabs to spaces before matching.
        assert_anchor_resolves(md, "Phase 1\t15\t3 months", "Phase 1 | 15 | 3 months")
      end

      it "table cell text spanning formatted content" do
        md = "| Name | Status |\n|------|--------|\n| Alpha | **Done** |"
        assert_anchor_resolves(md, "Done", "Done")
      end

      it "table cell text with inline code" do
        md = "| Func | Desc |\n|------|------|\n| `run` | Runs it |"
        assert_anchor_resolves(md, "run", "run")
      end

      it "mermaid label text broken by <br/> tags" do
        md = "```mermaid\nflowchart LR\n  Queue[\"assignment — first<br/>fetching device wins\"] --> Printer\n```"
        # The browser reads the rendered label back without the tag —
        # "first<br/>fetching" is selected as "firstfetching".
        assert_anchor_resolves(md, "firstfetching device wins", "first<br/>fetching device wins")
      end

      it "heading text (strips # markers)" do
        assert_anchor_resolves(
          "# My Heading\n\nContent here.",
          "My Heading",
          "My Heading"
        )
      end

      it "blockquote text" do
        assert_anchor_resolves(
          "> This is quoted text.\n\nNormal text.",
          "This is quoted text.",
          "This is quoted text."
        )
      end

      it "list item text" do
        assert_anchor_resolves(
          "- First item\n- Second item",
          "Second item",
          "Second item"
        )
      end

      it "multiple occurrences with formatting" do
        md = "Say `hello` friend. Say `hello` again."
        # First occurrence
        t1 = assert_anchor_resolves(md, "hello", "hello", occurrence: 1)
        # Second occurrence
        t2 = assert_anchor_resolves(md, "hello", "hello", occurrence: 2)
        expect(t2.anchor_start).to be > t1.anchor_start
      end

      it "text with emoji before formatted content" do
        assert_anchor_resolves(
          "Hello 🌍 **world** end.",
          "Hello 🌍 world end",
          "Hello 🌍 **world** end"
        )
      end

      it "inline code containing emoji" do
        assert_anchor_resolves(
          "Run `cmd 🚀` now.",
          "Run cmd 🚀 now",
          "Run `cmd 🚀` now"
        )
      end

      it "fenced code block text" do
        md = "# Plan\n\n```ruby\ndef hello\n  puts 'hi'\nend\n```\n\nDone."
        assert_anchor_resolves(md, "def hello", "def hello")
      end

      it "plain text still works via exact match (fast path)" do
        assert_anchor_resolves(
          "Plain text without any formatting.",
          "without any",
          "without any"
        )
      end
    end

    # Commenting on a line that carries a citation. The reader sees a
    # superscript number where the source says `[^label]`, and sweeping a
    # selection across the line hands back exactly what they saw — so the
    # citation is where the anchor has to survive a change of alphabet.
    context "when anchor text crosses a footnote citation" do
      it "resolves a selection swept through the citation" do
        assert_anchor_resolves(
          "The claim holds.[^data] The rest follows.\n\n[^data]: Evidence.",
          "The claim holds.1 The rest follows.",
          "The claim holds.[^data] The rest follows."
        )
      end

      # A selection that stops on the marker was a selection of the prose;
      # the number is punctuation the reader swept up on the way past. Half
      # a citation is not a range anyone can act on.
      it "leaves the citation out when the selection merely ends on it" do
        assert_anchor_resolves(
          "The claim holds.[^data] The rest follows.\n\n[^data]: Evidence.",
          "The claim holds.1",
          "The claim holds."
        )
      end

      it "numbers by first reference, not by definition order" do
        assert_anchor_resolves(
          "See this[^second] and that[^first].\n\n[^first]: One.\n[^second]: Two.",
          "See this1 and that2.",
          "See this[^second] and that[^first]."
        )
      end

      it "gives a twice-cited label the same number both times" do
        assert_anchor_resolves(
          "Here[^a] and later[^b] and again[^a].\n\n[^a]: One.\n[^b]: Two.",
          "and again1.",
          "and again[^a]."
        )
      end
    end

    # A paragraph hard-wrapped in the source is one flowing line on screen.
    # The browser collapses the wrap to a space; the source still has a
    # newline. Every selection that crossed a wrapped line used to be refused
    # — citations had nothing to do with it.
    context "when anchor text crosses a hard-wrapped line" do
      it "resolves plain prose spanning a source line break" do
        assert_anchor_resolves(
          "Watch the error rate for a full\nweek before widening.",
          "error rate for a full week before widening",
          "error rate for a full\nweek before widening"
        )
      end

      it "resolves a wrapped line that also carries a link" do
        assert_anchor_resolves(
          "The numbers live in\n[§2.1](#section-2-1), so read on.",
          "numbers live in §2.1, so read on",
          "numbers live in\n[§2.1](#section-2-1), so read on"
        )
      end
    end

    it "handles missing anchor_text gracefully" do
      thread = plan.comment_threads.create!(
        plan_version: plan.current_plan_version,
        created_by_user: user
      )
      expect(thread.anchor_start).to be_nil
    end
  end

  describe "mark_out_of_date_for_new_version! with positions" do
    it "keeps a comment pinned through a one-character edit inside its quote" do
      thread = plan.comment_threads.create!(plan_version: plan.current_plan_version,
        created_by_user: user, anchor_text: "unit tests")
      position = content.index("unit tests") + 6
      new_content = content.sub("unit tests", "unit tasts")
      version = Coplan::PlanVersion.create!(plan: plan, revision: 2,
        content_markdown: new_content, actor_type: "human", actor_id: user.id,
        operations_json: [ { "op" => "replace_exact", "old_text" => "e", "new_text" => "a",
          "resolved_range" => [ position, position + 1 ], "new_range" => [ position, position + 1 ] } ])
      plan.update!(current_plan_version: version, current_revision: 2)

      Coplan::CommentThread.mark_out_of_date_for_new_version!(version)
      expect(thread.reload).not_to be_out_of_date
      expect(thread.anchor_text).to eq("unit tasts")
      expect(thread.anchor_revision).to eq(2)
    end

    it "keeps a quote pinned through a burst of typing inside it and an undo" do
      thread = plan.comment_threads.create!(plan_version: plan.current_plan_version,
        created_by_user: user, anchor_text: "unit tests")
      position = content.index("unit tests") + "unit ".length
      inserted = "asdfdsaasdf"
      expanded = content.dup.insert(position, inserted)
      version2 = Coplan::PlanVersion.create!(plan: plan, revision: 2,
        content_markdown: expanded, actor_type: "human", actor_id: user.id,
        operations_json: [ { "op" => "replace_exact", "old_text" => "", "new_text" => inserted,
          "resolved_range" => [ position, position ], "new_range" => [ position, position + inserted.length ] } ])
      plan.update!(current_plan_version: version2, current_revision: 2)

      Coplan::CommentThread.mark_out_of_date_for_new_version!(version2)
      expect(thread.reload).not_to be_out_of_date
      expect(thread.anchor_text).to eq("unit #{inserted}tests")
      expect(thread.anchor_end).to eq(position + inserted.length + "tests".length)

      version3 = Coplan::PlanVersion.create!(plan: plan, revision: 3,
        content_markdown: content, actor_type: "human", actor_id: user.id,
        operations_json: [ { "op" => "replace_exact", "old_text" => inserted, "new_text" => "",
          "resolved_range" => [ position, position + inserted.length ], "new_range" => [ position, position ] } ])
      plan.update!(current_plan_version: version3, current_revision: 3)

      Coplan::CommentThread.mark_out_of_date_for_new_version!(version3)
      expect(thread.reload).not_to be_out_of_date
      expect(thread.anchor_text).to eq("unit tests")
      expect(thread.anchor_revision).to eq(3)
    end

    it "does NOT mark outdated when edit is in unrelated section" do
      thread = plan.comment_threads.create!(
        plan_version: plan.current_plan_version,
        created_by_user: user, anchor_text: "unit tests"
      )

      # Edit the timeline section (after the anchor)
      new_content = content.sub("Q1 2026", "Q2 2026")
      anchor_pos = content.index("Q1 2026")
      version2 = Coplan::PlanVersion.create!(
        plan: plan, revision: 2,
        content_markdown: new_content, actor_type: "human", actor_id: user.id,
        operations_json: [ { "op" => "replace_exact", "resolved_range" => [ anchor_pos, anchor_pos + 7 ], "new_range" => [ anchor_pos, anchor_pos + 7 ], "delta" => 0 } ]
      )
      plan.update!(current_plan_version: version2, current_revision: 2)

      Coplan::CommentThread.mark_out_of_date_for_new_version!(version2)
      thread.reload
      expect(thread.out_of_date).to be false
    end

    it "marks outdated when edit overlaps with anchor" do
      thread = plan.comment_threads.create!(
        plan_version: plan.current_plan_version,
        created_by_user: user, anchor_text: "unit tests"
      )

      # Edit that directly modifies the anchored text
      unit_test_pos = content.index("unit tests")
      new_content = content.sub("unit tests", "integration tests")
      version2 = Coplan::PlanVersion.create!(
        plan: plan, revision: 2,
        content_markdown: new_content, actor_type: "human", actor_id: user.id,
        operations_json: [ { "op" => "replace_exact", "resolved_range" => [ unit_test_pos, unit_test_pos + 10 ], "new_range" => [ unit_test_pos, unit_test_pos + 17 ], "delta" => 7 } ]
      )
      plan.update!(current_plan_version: version2, current_revision: 2)

      Coplan::CommentThread.mark_out_of_date_for_new_version!(version2)
      thread.reload
      expect(thread.out_of_date).to be true
    end

    it "reattaches an out-of-date quote when an undo restores it at the same position" do
      thread = plan.comment_threads.create!(plan_version: plan.current_plan_version,
        created_by_user: user, anchor_text: "unit tests")
      position = content.index("unit tests")
      replacement = "integration tests"
      changed = content.sub("unit tests", replacement)
      version2 = Coplan::PlanVersion.create!(plan: plan, revision: 2,
        content_markdown: changed, actor_type: "human", actor_id: user.id,
        operations_json: [ { "op" => "replace_exact", "old_text" => "unit tests", "new_text" => replacement,
          "resolved_range" => [ position, position + 10 ], "new_range" => [ position, position + replacement.length ] } ])
      plan.update!(current_plan_version: version2, current_revision: 2)
      Coplan::CommentThread.mark_out_of_date_for_new_version!(version2)
      expect(thread.reload).to be_out_of_date

      version3 = Coplan::PlanVersion.create!(plan: plan, revision: 3,
        content_markdown: content, actor_type: "human", actor_id: user.id,
        operations_json: [ { "op" => "replace_exact", "old_text" => replacement, "new_text" => "unit tests",
          "resolved_range" => [ position, position + replacement.length ], "new_range" => [ position, position + 10 ] } ])
      plan.update!(current_plan_version: version3, current_revision: 3)
      Coplan::CommentThread.mark_out_of_date_for_new_version!(version3)

      expect(thread.reload).not_to be_out_of_date
      expect(thread.anchor_revision).to eq(3)
      expect(thread.anchor_start).to eq(position)
    end

    it "shifts anchor positions when edit is before anchor" do
      thread = plan.comment_threads.create!(
        plan_version: plan.current_plan_version,
        created_by_user: user, anchor_text: "unit tests"
      )
      original_start = thread.anchor_start

      # Insert text before the anchor
      new_content = content.sub("First section.", "First longer section with more detail.")
      first_pos = content.index("First section.")
      first_len = "First section.".length
      new_len = "First longer section with more detail.".length
      version2 = Coplan::PlanVersion.create!(
        plan: plan, revision: 2,
        content_markdown: new_content, actor_type: "human", actor_id: user.id,
        operations_json: [ { "op" => "replace_exact", "resolved_range" => [ first_pos, first_pos + first_len ], "new_range" => [ first_pos, first_pos + new_len ], "delta" => new_len - first_len } ]
      )
      plan.update!(current_plan_version: version2, current_revision: 2)

      Coplan::CommentThread.mark_out_of_date_for_new_version!(version2)
      thread.reload
      expect(thread.out_of_date).to be false
      expect(thread.anchor_start).to eq(original_start + (new_len - first_len))
    end

    it "marks out-of-date when thread lacks positional data" do
      thread = plan.comment_threads.create!(
        plan_version: plan.current_plan_version,
        created_by_user: user, anchor_text: "unit tests"
      )
      thread.update_columns(anchor_start: nil, anchor_end: nil, anchor_revision: nil)

      new_content = content.sub("Q1 2026", "Q2 2026")
      anchor_pos = content.index("Q1 2026")
      version2 = Coplan::PlanVersion.create!(
        plan: plan, revision: 2,
        content_markdown: new_content, actor_type: "human", actor_id: user.id,
        operations_json: [ { "op" => "replace_exact", "resolved_range" => [ anchor_pos, anchor_pos + 7 ], "new_range" => [ anchor_pos, anchor_pos + 7 ], "delta" => 0 } ]
      )
      plan.update!(current_plan_version: version2, current_revision: 2)

      Coplan::CommentThread.mark_out_of_date_for_new_version!(version2)
      thread.reload
      expect(thread.out_of_date).to be true
    end

    { "ASCII" => "", "non-ASCII" => "café — 同じ " }.each do |label, accent|
      context "on a long #{label} plan" do
        let(:content) do
          sections = (1..30).map { |index| "## Section #{index}\n\nParagraph #{index} covers #{accent}topic #{index} in some detail.\n" }
          rows = (1..20).map { |index| "| row #{index} #{accent}| note `#{index}\\|x` |\n" }
          "# Plan\n\n#{sections.join("\n")}\n| Name | Note |\n|---|---|\n#{rows.join}| Intro | `a\\|b` |\n| next | row |\n"
        end

        def thread_on(text, **columns)
          thread = plan.comment_threads.create!(plan_version: plan.current_plan_version, created_by_user: user, anchor_text: text)
          thread.update_columns(**columns) if columns.any?
          thread
        end

        # An edit after every thread. Out-of-date threads keep their old
        # offsets, so an edit before them would move their range.
        def save_unrelated_edit
          added = "\nClosing notes.\n"
          new_content = content + added
          version = Coplan::PlanVersion.create!(plan: plan, revision: 2,
            content_markdown: new_content, actor_type: "human", actor_id: user.id,
            operations_json: [ { "op" => "replace_exact", "old_text" => "", "new_text" => added,
              "resolved_range" => [ content.length, content.length ], "new_range" => [ content.length, new_content.length ] } ])
          plan.update!(current_plan_version: version, current_revision: 2)
          allow(Coplan::CommentThread).to receive(:strip_markdown).and_call_original
          Coplan::CommentThread.mark_out_of_date_for_new_version!(version)
          expect(Coplan::CommentThread).not_to have_received(:strip_markdown).with(new_content)
        end

        it "re-checks out-of-date quotes that cannot reattach without extracting the whole plan" do
          current = thread_on("topic 2 in some detail")
          changed = [
            thread_on("topic 5 in some detail", out_of_date: true, anchor_text: "topic 5 in more detail"),
            thread_on("topic 9 in some detail", out_of_date: true, status: "resolved", anchor_text: "topic 9 in less detail"),
            thread_on("row 4", out_of_date: true, anchor_text: "row 40")
          ]

          save_unrelated_edit

          expect(changed.map { |thread| thread.reload.out_of_date }).to all(be true)
          expect(current.reload).not_to be_out_of_date
          expect(current.anchor_revision).to eq(2)
        end

        it "reattaches open and resolved quotes whose text is back at their range" do
          open_thread = thread_on("topic 7 in some detail", out_of_date: true)
          resolved_thread = thread_on("row 12", out_of_date: true, status: "resolved")

          save_unrelated_edit

          [ open_thread, resolved_thread ].each do |thread|
            expect(thread.reload).not_to be_out_of_date
            expect(thread.anchor_revision).to eq(2)
          end
          expect(resolved_thread.status).to eq("resolved")
        end

        it "reattaches a quote that includes unmapped table text after its range" do
          # The re-anchor loop stores what the reader saw: the cell after the
          # range, whose escaped pipe has no source position.
          thread = thread_on("Intro", out_of_date: true, anchor_text: "Intro a|b")

          save_unrelated_edit

          expect(thread.reload).not_to be_out_of_date
        end
      end
    end
  end

  describe "#anchor_valid?" do
    it "returns true for non-outdated thread" do
      thread = create(:comment_thread, plan: plan, anchor_text: "First section")
      expect(thread.anchor_valid?).to be true
    end

    it "returns false for outdated thread" do
      thread = create(:comment_thread, plan: plan, anchor_text: "First section", out_of_date: true)
      expect(thread.anchor_valid?).to be false
    end

    it "returns true for non-anchored thread" do
      thread = create(:comment_thread, plan: plan)
      expect(thread.anchor_valid?).to be true
    end
  end

  describe "#anchor_occurrence_index with inline formatting" do
    it "returns the correct 0-based index for text spanning inline code" do
      md = "# Plan\n\nSay `hello` to the world. Then say `hello` again."
      p = Coplan::Plan.create!(title: "Occ Plan", created_by_user: user)
      v = Coplan::PlanVersion.create!(
        plan: p, revision: 1,
        content_markdown: md, actor_type: "human", actor_id: user.id
      )
      p.update!(current_plan_version: v, current_revision: 1)

      # Create a thread anchored to the second "hello" (occurrence 2)
      thread = p.comment_threads.create!(
        plan_version: p.current_plan_version,
        created_by_user: user,
        anchor_text: "hello",
        anchor_occurrence: 2
      )

      expect(thread.anchor_start).to be_present
      # The frontend sees stripped text; occurrence_index should be 1 (0-based)
      expect(thread.anchor_occurrence_index).to eq(1)
    end

    it "returns 0 for the first occurrence" do
      md = "# Plan\n\nHello **world** today."
      p = Coplan::Plan.create!(title: "First Occ", created_by_user: user)
      v = Coplan::PlanVersion.create!(
        plan: p, revision: 1,
        content_markdown: md, actor_type: "human", actor_id: user.id
      )
      p.update!(current_plan_version: v, current_revision: 1)

      thread = p.comment_threads.create!(
        plan_version: p.current_plan_version,
        created_by_user: user,
        anchor_text: "Hello world today"
      )

      expect(thread.anchor_occurrence_index).to eq(0)
    end

    # Resolution and counting read the same text or they disagree about which
    # copy of a repeated phrase this is, and the highlight lands on the wrong
    # one. Only a phrase that both repeats and crosses a wrapped line can tell
    # the two apart: unfolded, the count finds no match at all and quietly
    # answers "the first one".
    it "counts a repeated phrase that spans a line break" do
      md = "Alpha the rate is fine\nhere. Beta.\n\nGamma the rate is fine\nhere. Delta."
      p = Coplan::Plan.create!(title: "Wrapped Occ", created_by_user: user)
      v = Coplan::PlanVersion.create!(
        plan: p, revision: 1,
        content_markdown: md, actor_type: "human", actor_id: user.id
      )
      p.update!(current_plan_version: v, current_revision: 1)

      thread = p.comment_threads.create!(
        plan_version: p.current_plan_version,
        created_by_user: user,
        anchor_text: "the rate is fine here",
        anchor_occurrence: 2
      )

      expect(thread.anchor_occurrence_index).to eq(1)
    end
  end

  describe ".strip_markdown (delegates to Plans::MarkdownTextExtractor)" do
    it "strips inline code backticks but keeps content" do
      stripped, pos_map = Coplan::CommentThread.strip_markdown("Hello `code` end")
      expect(stripped).to include("Hello code end")
      # Verify position map points to the actual content chars, not backticks
      code_idx = stripped.index("code")
      expect("Hello `code` end"[pos_map[code_idx]]).to eq("c")
    end

    it "strips bold markers" do
      stripped, _ = Coplan::CommentThread.strip_markdown("Hello **bold** end")
      expect(stripped).to include("Hello bold end")
    end

    it "strips italic markers" do
      stripped, _ = Coplan::CommentThread.strip_markdown("Hello *italic* end")
      expect(stripped).to include("Hello italic end")
    end

    it "strips strikethrough markers" do
      stripped, _ = Coplan::CommentThread.strip_markdown("Hello ~~old~~ end")
      expect(stripped).to include("Hello old end")
    end

    it "strips link syntax, keeping link text" do
      stripped, _ = Coplan::CommentThread.strip_markdown("See [docs](http://example.com) here")
      expect(stripped).to include("See docs here")
      expect(stripped).not_to include("http://")
    end

    it "extracts table cell text without pipes or separators" do
      md = "| A | B |\n|---|---|\n| 1 | 2 |"
      stripped, _ = Coplan::CommentThread.strip_markdown(md)
      expect(stripped).to include("A")
      expect(stripped).to include("B")
      expect(stripped).to include("1")
      expect(stripped).to include("2")
      expect(stripped).not_to include("|")
      expect(stripped).not_to include("---")
    end

    it "extracts heading text without # markers" do
      stripped, _ = Coplan::CommentThread.strip_markdown("## My Heading")
      expect(stripped).to include("My Heading")
      expect(stripped).not_to include("#")
    end

    it "extracts blockquote text without > markers" do
      stripped, _ = Coplan::CommentThread.strip_markdown("> Quoted text")
      expect(stripped).to include("Quoted text")
      expect(stripped).not_to include(">")
    end

    it "extracts list item text without bullet markers" do
      stripped, _ = Coplan::CommentThread.strip_markdown("- Item one\n- Item two")
      expect(stripped).to include("Item one")
      expect(stripped).to include("Item two")
      expect(stripped).not_to include("-")
    end

    it "handles nested formatting" do
      stripped, _ = Coplan::CommentThread.strip_markdown("**bold _and_ italic**")
      expect(stripped).to include("bold and italic")
    end

    it "preserves position map integrity across complex markdown" do
      md = "# Title\n\nHello `world` and **bold** end."
      stripped, pos_map = Coplan::CommentThread.strip_markdown(md)

      # Every non-sentinel character in stripped should map back to a valid raw position.
      # Sentinel values (-1) are synthetic separators between block elements.
      stripped.each_char.with_index do |char, i|
        raw_pos = pos_map[i]
        next if raw_pos == -1
        expect(raw_pos).to be >= 0
        expect(raw_pos).to be < md.length
        expect(md[raw_pos]).to eq(char), "stripped[#{i}]=#{char.inspect} but md[#{raw_pos}]=#{md[raw_pos].inspect}"
      end
    end

    it "handles multibyte characters correctly in position mapping" do
      md = "Hello 🌍 `world` end"
      stripped, pos_map = Coplan::CommentThread.strip_markdown(md)

      stripped.each_char.with_index do |char, i|
        raw_pos = pos_map[i]
        next if raw_pos == -1
        expect(raw_pos).to be >= 0
        expect(raw_pos).to be < md.length
        expect(md[raw_pos]).to eq(char), "stripped[#{i}]=#{char.inspect} but md[#{raw_pos}]=#{md[raw_pos].inspect}"
      end
    end

    it "inserts spaces between table cells" do
      md = "| A | B |\n|---|---|\n| 1 | 2 |"
      stripped, _ = Coplan::CommentThread.strip_markdown(md)
      # Cells should be space-separated, rows newline-separated
      expect(stripped).to include("A B")
      expect(stripped).to include("1 2")
    end

    it "preserves softbreaks as newlines" do
      stripped, _ = Coplan::CommentThread.strip_markdown("Line one\nline two")
      expect(stripped).to include("Line one\nline two")
    end

    it "substitutes a footnote citation with the number the reader sees" do
      stripped, _ = Coplan::CommentThread.strip_markdown("A claim.[^src] Next.\n\n[^src]: Source.")
      expect(stripped).to include("A claim.1 Next.")
    end

    # The digits spell nothing that exists in the source, so they carry the
    # -1 sentinel every other synthetic character does. The position-map
    # integrity example above is what would catch a real index here.
    it "maps citation digits to sentinel positions" do
      md = "A claim.[^src] Next.\n\n[^src]: Source."
      stripped, pos_map = Coplan::CommentThread.strip_markdown(md)
      expect(pos_map[stripped.index("1")]).to eq(-1)
    end
  end

  describe ".fold_whitespace" do
    it "collapses a run onto its first source position" do
      folded, map = Coplan::CommentThread.fold_whitespace("a \n b", [ 0, 1, 2, 3, 4 ])
      expect(folded).to eq("a b")
      expect(map).to eq([ 0, 1, 4 ])
    end

    it "leaves text without runs untouched" do
      folded, map = Coplan::CommentThread.fold_whitespace("a b", [ 0, 1, 2 ])
      expect(folded).to eq("a b")
      expect(map).to eq([ 0, 1, 2 ])
    end
  end

  describe "#anchor_context_with_highlight" do
    it "returns context around the anchor with bold markers" do
      thread = plan.comment_threads.create!(
        plan_version: plan.current_plan_version,
        created_by_user: user, anchor_text: "unit tests"
      )

      context = thread.anchor_context_with_highlight(chars: 20)
      expect(context).to include("**unit tests**")
    end

    it "returns nil for non-anchored threads" do
      thread = create(:comment_thread, plan: plan)
      expect(thread.anchor_context_with_highlight).to be_nil
    end
  end
end

RSpec.describe Coplan::CommentThread, "structured source anchor tracking" do
  let(:user) { create(:coplan_user) }
  let(:content) { "# Plan\n\n| A | B |\n|---|---|\n| same | same |\n|||\n" }
  let(:plan) do
    Coplan::Plan.create!(title: "Source tracking", created_by_user: user).tap do |p|
      version = create(:plan_version, plan: p, revision: 1, content_markdown: content)
      p.update!(current_plan_version: version, current_revision: 1)
    end
  end
  let(:target) do
    html = Commonmarker.to_html(content, options: { render: { sourcepos: true } }, plugins: { syntax_highlighter: nil })
    doc = Coplan::Plans::SourceTargets.new(content).annotate(Nokogiri::HTML.fragment(html))
    JSON.parse(doc.css("[data-source-target]")[3]["data-source-target"])
  end
  let!(:thread) do
    plan.comment_threads.create!(plan_version: plan.current_plan_version, created_by_user: user,
      source_token: target["token"])
  end

  def replace_content(new_content)
    Coplan::Plans::ReplaceContent.call(plan: plan, new_content: new_content, base_revision: plan.current_revision,
      actor_type: "human", actor_id: user.id)
    thread.reload
  end

  it "moves the exact duplicate's range through unrelated edits" do
    replace_content("Preface 🌱\n\n#{content}")
    expect(thread).to have_attributes(anchor_start: target["start"] + "# #{plan.title}\n\nPreface 🌱\n\n".length,
      anchor_revision: 2, out_of_date: false, anchor_kind: "table_cell")
    expect(plan.current_content[thread.anchor_start...thread.anchor_end]).to eq(" same ")
  end

  it "marks an edited target out of date instead of finding an identical neighbor" do
    new_content = content.dup
    new_content[target["start"]...target["end"]] = " changed "
    replace_content(new_content)
    expect(thread).to be_out_of_date
    expect(thread.out_of_date_since_version).to eq(plan.current_plan_version)
  end

  it "invalidates a removed row" do
    replace_content(content.sub("| same | same |\n", ""))
    expect(thread).to be_out_of_date
  end
  it "marks a cell out of date when a nonoverlapping edit removes the table grammar" do
    replace_content(content.sub("|---|---|", "No table delimiter"))
    expect(thread).to be_out_of_date
    expect(thread.anchor_context_with_highlight).to include("** same **")
    expect(thread.anchor_context_with_highlight).to include("|---|---|")
  end
  it "retains original source context after a complete rewrite" do
    replace_content("# Empty plan")
    expect(thread).to be_out_of_date
    expect(thread.anchor_context_with_highlight).to include("** same **")
  end
end
