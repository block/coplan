require "rails_helper"

RSpec.describe "Large editor draft backups", type: :system do
  let(:author) { create(:coplan_user, email: "large-draft@example.com") }
  let(:plan) { Coplan::Plans::Create.call(title: "Large backup", content: "Saved content", user: author) }

  before do
    visit sign_in_path
    fill_in "Email address", with: author.email
    click_button "Sign In"
    expect(page).to have_current_path(root_path)
    visit plan_edit_page_path(plan)
    expect(page).to have_css('[aria-label="Document body"]')
  end

  it "backs up a draft larger than localStorage and preserves newer writes during cleanup" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const form = document.querySelector("form.document-editor");
        const controller = window.Stimulus.getControllerForElementAndIdentifier(form, "coplan--editor");
        const storage = await import("coplan/draft_storage");
        const content = "# Large backup\\n\\n```\\n" + "雪x".repeat(1500000) + "\\n```";
        controller.base = {...controller.base, content};
        controller.snapshot = () => ({content: content + "\\nLocal edit", title: "Large backup", tags: ""});
        controller.inputOrigins = new controller.InputOrigins(content);
        controller.blocked = true; // Keep the test draft out of the save queue.
        await controller.persistDraft();
        const first = (await storage.draftEntries(controller.draftPrefix())).find(d => d.key === controller.draftKey());
        const data = first && JSON.parse(first.raw);
        await controller.restoreDraft();
        const restored = controller.textareaTarget.value === data.content && controller.base.content === content &&
          controller.recoveredDraft.data.inputOrigins.source === content;
        const newer = JSON.stringify({...data, content: data.content + "\\nNewer edit"});
        await storage.writeDraft(first.key, newer);
        await storage.removeDraft(first.key, first.raw);
        const retained = (await storage.draftEntries(controller.draftPrefix())).find(d => d.key === first.key);
        const result = {state: controller.statusTarget.dataset.state, large: first.raw.length > 8000000,
          content: data.content === content + "\\nLocal edit", base: data.base.content === content,
          provenance: data.inputOrigins.source === content, restored, newerRetained: retained.raw === newer};
        // A queued backup cannot resurrect after the acknowledged draft is cleared.
        const writing = storage.writeDraft(first.key, first.raw);
        const removing = storage.removeDraft(first.key);
        await Promise.all([writing, removing]);
        result.cleared = !(await storage.draftEntries(controller.draftPrefix())).length;
        controller.blocked = false;
        done(result);
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to include("large" => true, "content" => true, "base" => true,
      "provenance" => true, "restored" => true, "newerRetained" => true, "cleared" => true)
    expect(result["state"]).not_to eq("error")
  end

  it "keeps small existing localStorage drafts readable" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const key = "coplan-test-legacy-" + crypto.randomUUID();
        const raw = JSON.stringify({content: "Offline Café 👩‍💻", revision: 1});
        localStorage.setItem(key, raw);
        const found = (await storage.draftEntries(key))[0];
        await storage.removeDraft(key, raw);
        done({matches: found.raw === raw, cleared: localStorage.getItem(key) === null});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("matches" => true, "cleared" => true)
  end

  it "explains backup failures without preventing a server save" do
    page.execute_script(<<~JS)
      const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
      controller.scheduleSave = () => {};
      IDBDatabase.prototype.transaction = () => { throw new DOMException("Storage full", "QuotaExceededError") };
    JS
    find('[aria-label="Document body"]').click
    page.send_keys(:end, " Local change")
    expect(page).to have_css('[data-coplan--editor-target="backupNotice"]', text: "Browser storage unavailable")
    %w[light dark].each do |theme|
      page.execute_script("document.documentElement.dataset.theme = arguments[0]", theme)
      page.save_screenshot(Rails.root.join("tmp/screenshots/editor-backups/#{theme}.png"))
    end
    page.execute_script(<<~JS)
      window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor").flush(true);
    JS
    expect(page).to have_css('[data-coplan--editor-target="statusText"]', text: "All changes saved", visible: :all)
    expect(page).not_to have_css('[data-coplan--editor-target="backupNotice"]')
    expect(plan.reload.current_content).to include("Local change")
  end

  it "keeps conflict details visible when the browser also cannot back up" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        controller.blocked = true;
        controller.fail("Review the overlapping edits");
        IDBDatabase.prototype.transaction = () => { throw new DOMException("Storage full", "QuotaExceededError") };
        await controller.persistDraft();
        done({conflict: controller.errorTarget.textContent, state: controller.statusTarget.dataset.state});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("conflict" => "Review the overlapping edits", "state" => "conflict")
    expect(page).to have_css('[data-coplan--editor-target="backupNotice"]', text: "Browser storage unavailable")
  end
end
