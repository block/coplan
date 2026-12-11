require "rails_helper"
require "coplan/performance_document"

RSpec.describe "Editing a large document", type: :system do
  [ false, true ].each do |lose_save_response|
    context(lose_save_response ? "when a save response is lost after commit" : "when save responses arrive") do
      it "saves a middle edit in the 3 MB demo without changing the remaining Unicode source" do
        author = create(:coplan_user, email: "large-document@example.com")
        source = Coplan::PerformanceDocument.source("3mb")
        plan = Coplan::Plans::Create.call(content: source, user: author, actor_type: "human")
        visit sign_in_path
        fill_in "Email address", with: author.email
        click_button "Sign In"
        expect(page).to have_current_path(library_page_path(author))

        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        visit plan_edit_page_path(plan)
        paragraph = find('[aria-label="Document body"] p', text: "Edit near middle: ready.", exact_text: true, wait: 60)
        opened = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        paragraph.click
        marker = " Saved from the browser — 雪 👩‍💻."
        expected_content = source.sub("Edit near middle: ready.", "Edit near middle: ready.#{marker}")
        if lose_save_response
          page.execute_script(<<~JS)
            const originalFetch = window.fetch
            window.fetch = async (...args) => {
              const dropResponse = args[1]?.method === "PATCH" && !window.lostSaveResponse
              // Let this request commit even if the editor's timer expires.
              // The fixture, rather than runner speed, controls response loss.
              const options = dropResponse ? { ...args[1], signal: undefined } : args[1]
              const response = await originalFetch(args[0], options)
              if (dropResponse) {
                window.lostSaveResponse = true
                const form = document.querySelector("form.document-editor")
                const editor = window.Stimulus.getControllerForElementAndIdentifier(form, "coplan--editor")
                queueMicrotask(() => editor.whenIdle().then(() => editor.refresh()))
                throw new TypeError("Lost save response after commit")
              }
              return response
            }
          JS
        end
        paragraph.send_keys(:end, marker)
        # Autosaves can split typing into several revisions. A live refresh can
        # confirm a save whose response was lost. Verify the final content
        # and revision rather than one particular acknowledgement path.
        expect(page).to have_css('[data-coplan--editor-target="statusText"]', text: /\A(?:All changes saved|Updated live) · v\d+\z/, visible: :all, wait: 60) { |status|
          plan.reload.current_content == expected_content && status.text(:all).end_with?(" · v#{plan.current_revision}")
        }
        expect(page.evaluate_script("window.lostSaveResponse")).to be(true) if lose_save_response
        saved = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        expect(plan.reload.current_content).to eq(expected_content)
        expect(page).not_to have_css('[data-coplan--editor-target="backupNotice"]')
        expect(page).not_to have_css('.document-editor__close-inline[data-state="error"]')
        File.write(Rails.root.join(lose_save_response ? "tmp/large-document-browser-recovery.json" : "tmp/large-document-browser.json"), JSON.pretty_generate(
          bytes: source.bytesize, open_seconds: opened - started, edit_and_save_seconds: saved - opened,
          exact_source_preserved: true
        ))
      rescue RSpec::Expectations::ExpectationNotMetError
        diagnostics = page.evaluate_script(<<~JS)
          (() => {
            const form = document.querySelector("form.document-editor")
            const editor = window.Stimulus?.getControllerForElementAndIdentifier(form, "coplan--editor")
            const messages = JSON.parse(document.body.dataset.coplanClientMessages || "{}")
            return {
              messageGroups: Object.keys(messages), savedMessage: messages.editor?.saved_version,
              status: editor?.statusTextTarget?.textContent, state: editor?.statusTarget?.dataset.state,
              revision: editor?.base?.revision, dirty: editor?.dirty(), active: editor?.active
            }
          })()
        JS
        diagnostics["databaseRevision"] = plan.reload.current_revision
        diagnostics["exactSourcePreserved"] = plan.current_content == source.sub("Edit near middle: ready.", "Edit near middle: ready.#{marker}")
        diagnostics["browserMessages"] = page.driver.browser.logs.get(:browser).map(&:message)
        warn "Large-document save diagnostics: #{diagnostics.to_json}"
        raise
      end
    end
  end
end
