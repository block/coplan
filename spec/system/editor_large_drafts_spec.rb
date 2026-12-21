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

  it "clears older copies shadowed by a recovered snapshot in either backend" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const key = "coplan-test-shadowed-" + crypto.randomUUID();
        const old = JSON.stringify({content: "Older", savedAt: 1, backupOrder: {writer: key, sequence: 1}});
        const recovered = JSON.stringify({content: "Recovered", savedAt: 2, backupOrder: {writer: key, sequence: 2}});
        const newer = JSON.stringify({content: "Newer peer", savedAt: 3, backupOrder: {writer: key, sequence: 3}});
        const empty = [];
        for (const [stored, checkpoint] of [[old, recovered], [recovered, old]]) {
          await storage.writeDraft(key, stored);
          localStorage.setItem(key, checkpoint);
          const chosen = (await storage.draftEntries(key))[0];
          if (chosen.raw !== recovered) throw new Error("Wrong recovered copy");
          await storage.removeDraft(key, chosen.raw);
          empty.push((await storage.draftEntries(key)).length === 0);
        }
        await storage.writeDraft(key, old);
        localStorage.setItem(key, newer);
        await storage.removeDraft(key, recovered);
        const preserved = (await storage.draftEntries(key))[0]?.raw === newer;
        await storage.removeDraft(key);
        done({empty, preserved});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("empty" => [ true, true ], "preserved" => true)
  end

  it "suspends autosave while a recovered new draft is being discarded", browser_sync: :manual do
    visit new_plan_path
    expect(page).to have_css('[aria-label="Document body"]', wait: 20)
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        controller.updateEditors("# Unwanted recovery\\n\\nUnsaved text.");
        controller.textareaTarget.value = "# Unwanted recovery\\n\\nUnsaved text.";
        controller.inputOrigins.record(controller.textareaTarget.value, "human");
        await controller.persistDraft();
        const original = IDBDatabase.prototype.transaction;
        let holding = true, entered, requests = 0;
        const started = new Promise(resolve => entered = resolve);
        IDBDatabase.prototype.transaction = function(...args) {
          const transaction = original.apply(this, args);
          if (holding && args[1] === "readwrite") {
            entered();
            const keepAlive = () => {
              transaction.objectStore("drafts").get(controller.draftKey()).onsuccess = () => { if (holding) keepAlive() };
            };
            keepAlive();
          }
          return transaction;
        };
        const request = controller.request;
        controller.request = async () => { requests++; throw new Error("Unexpected save while discarding") };
        controller.refresh = async () => {};
        try {
          controller.scheduleSave(25);
          const discarding = controller.discardDraft();
          await started;
          // Also try a queued retry/manual save while cleanup is pending.
          controller.scheduleSave(25);
          await new Promise(resolve => setTimeout(resolve, 75));
          await controller.flush(true);
          holding = false;
          await discarding;
          done({requests, reverted: controller.textareaTarget.value === controller.base.content,
            idle: !controller.discarding && !controller.element.inert});
        } finally { holding = false; IDBDatabase.prototype.transaction = original; controller.request = request }
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("requests" => 0, "reverted" => true, "idle" => true)
    expect(author.created_plans.where(title: "Unwanted recovery")).not_to exist
  end

  it "does not recreate a backup from lifecycle events while discard is pending", browser_sync: :manual do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        controller.blocked = true;
        controller.updateEditors("# Discard this draft");
        controller.textareaTarget.value = "# Discard this draft";
        await controller.persistDraft();
        const original = controller.discardTrackedDrafts.bind(controller);
        let release, entered;
        const held = new Promise(resolve => release = resolve);
        const started = new Promise(resolve => entered = resolve);
        controller.discardTrackedDrafts = async (...args) => { await original(...args); entered(); await held };
        controller.refresh = async () => {};
        const discarding = controller.discardDraft();
        await started;
        await controller.persistDraft(); // Focus, refresh and disconnect use this producer.
        controller.beforeUnload({preventDefault() {}});
        release();
        await discarding;
        const entries = await storage.draftEntries(controller.draftPrefix());
        done({remaining: entries.length});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("remaining" => 0)
  end

  %w[discardDraft discardChanges].each do |method|
    [ false, true ].each do |finish_discard_first|
      it "cancels pending legacy recovery on #{method} (discard finishes first: #{finish_discard_first})", browser_sync: :manual do
        result = page.evaluate_async_script(<<~'JS', method, finish_discard_first)
          const method = arguments[0], finishDiscardFirst = arguments[1], done = arguments[2];
          (async () => {
            const storage = await import("coplan/draft_storage");
            const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
            const content = "# Discard this recovered draft";
            controller.updateEditors(content);
            controller.textareaTarget.value = content;
            controller.inputOrigins.record(content, "unknown");
            controller.blocked = true;
            const raw = controller.draftSnapshot(), key = controller.draftPrefix() + "recovered";
            await storage.writeDraft(key, raw);
            controller.recoveredDraft = {key, raw, retirement: await controller.draftRetirement(raw)};
            controller.legacyDraft = {key: `coplan-editor-draft-${controller.planIdValue}`,
              raw: JSON.stringify({content: "# Older legacy draft", revision: 1}), data: {content: "# Older legacy draft", revision: 1}};
            let releaseBackup, enteredBackup, releaseDiscard, enteredDiscard;
            const backupGate = new Promise(resolve => releaseBackup = resolve);
            const backupStarted = new Promise(resolve => enteredBackup = resolve);
            const discardGate = new Promise(resolve => releaseDiscard = resolve);
            const discardStarted = new Promise(resolve => enteredDiscard = resolve);
            const persist = controller.persistDraft.bind(controller), cleanup = controller.discardTrackedDrafts.bind(controller);
            let first = true;
            controller.persistDraft = async () => {
              const hold = first; first = false;
              const backedUp = await persist();
              if (hold) { enteredBackup(); await backupGate; }
              return backedUp;
            };
            controller.discardTrackedDrafts = async (...args) => { await cleanup(...args); enteredDiscard(); await discardGate; };
            controller.refresh = async () => {};
            const review = controller.reviewLegacyDraft({currentTarget: document.createElement("button")});
            await backupStarted;
            const discarding = controller[method]();
            await discardStarted;
            if (finishDiscardFirst) { releaseDiscard(); await discarding; releaseBackup(); }
            else { releaseBackup(); await review; releaseDiscard(); }
            await Promise.all([review, discarding]);
            const entries = await storage.draftEntries(controller.draftPrefix());
            done({remaining: entries.length, reverted: controller.textareaTarget.value === controller.base.content,
              requiresConsent: controller.blocked, idle: !controller.discarding && !controller.element.inert});
          })().catch(error => done({failure: error.stack}));
        JS
        expect(result).to eq("remaining" => 0, "reverted" => true, "requiresConsent" => false, "idle" => true)
        expect(plan.reload.current_content).to eq("# Large backup\n\nSaved content")
      end
    end
  end

  it "retires saved backups across tabs even when deletion fails" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const base = {...controller.base};
        const raw = JSON.stringify({...base, content: "Acknowledged edit", base, savedAt: 1});
        const key = controller.draftKey();
        const recoveredKey = controller.draftPrefix() + "recovered-acknowledged";
        await storage.writeDraft(key, raw);
        controller.ownedDraft = {key, indexed: true};
        await storage.writeDraft(recoveredKey, raw);
        controller.recoveredDraft = {key: recoveredKey, raw,
          retirement: JSON.stringify({digest: await storage.draftDigest(raw), savedAt: 1})};
        const original = IDBDatabase.prototype.transaction;
        IDBDatabase.prototype.transaction = () => { throw new DOMException("Tab closed", "AbortError") };
        const cleanup = controller.clearDraft(); // The save response acknowledged this snapshot.
        const markers = [key, recoveredKey].every(key => localStorage.getItem("coplan-discarded-" + key));
        await cleanup;
        controller.pendingDiscards = undefined;
        controller.recoveredDraft = null;
        sessionStorage.clear();
        controller.token = crypto.randomUUID();
        // Another writer intentionally restored the former base; B must not return.
        controller.base = base;
        IDBDatabase.prototype.transaction = original;
        await controller.restoreDraft();
        done({markers, recovered: !!controller.recoveredDraft});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("markers" => true, "recovered" => false)
  end

  [ false, true ].each do |retired_during_cleanup|
    it "keeps an acknowledged backup retired when older recovery cleanup runs (concurrent: #{retired_during_cleanup})" do
      result = page.evaluate_async_script(<<~JS, retired_during_cleanup)
        const concurrent = arguments[0], done = arguments[1];
        (async () => {
          const storage = await import("coplan/draft_storage");
          const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
          const base = {...controller.base};
          const key = controller.draftPrefix() + "acknowledged-in-another-tab";
          const old = JSON.stringify({...base, content: "Older recovered edit", base, savedAt: 1});
          const saved = JSON.stringify({...base, content: "Newer acknowledged edit", base, savedAt: 2});
          await storage.writeDraft(key, saved);
          // The owning tab saved this slot, but failed to delete its backup.
          const retire = () => localStorage.setItem("coplan-discarded-" + key, "1");
          if (concurrent) {
            const retirement = controller.draftRetirement.bind(controller);
            controller.draftRetirement = async raw => { retire(); return retirement(raw) };
          } else retire();
          // Another tab still holds an older recovery snapshot of the slot.
          await controller.discardTrackedDrafts([{key, raw: old}]);
          controller.pendingDiscards = undefined;
          sessionStorage.clear();
          controller.recoveredDraft = null;
          // A later visit sees the intentionally restored server content.
          controller.base = base;
          await controller.restoreDraft();
          done({recovered: !!controller.recoveredDraft, remaining: (await storage.draftEntries(key)).length});
        })().catch(error => done({error: error.stack}));
      JS
      expect(result).to eq("recovered" => false, "remaining" => 0)
    end
  end

  [ false, true ].each do |ordered|
    [ false, true ].each do |concurrent|
      [ false, true ].each do |unsaved|
        it "preserves snapshot retirement and unsaved work (ordered: #{ordered}, concurrent: #{concurrent}, unsaved: #{unsaved})" do
          result = page.evaluate_async_script(<<~JS, ordered, concurrent, unsaved)
            const [ordered, concurrent, unsaved, done] = arguments;
            (async () => {
              const storage = await import("coplan/draft_storage");
              const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
              const base = {...controller.base};
              const key = controller.draftPrefix() + "retired-snapshot";
              const snapshot = sequence => JSON.stringify({...base, content: "Copy " + sequence, base,
                savedAt: 100, ...(ordered ? {backupOrder: {writer: key, sequence}} : {})});
              const old = snapshot(1), retired = snapshot(2), stored = unsaved ? snapshot(3) : retired;
              await storage.writeDraft(key, stored);
              const marker = await controller.draftRetirement(retired);
              const retire = () => localStorage.setItem("coplan-discarded-" + key, marker);
              if (concurrent) {
                const retirement = controller.draftRetirement.bind(controller);
                controller.draftRetirement = async raw => { retire(); return retirement(raw) };
              } else retire();
              await controller.discardTrackedDrafts([{key, raw: old}]);
              controller.pendingDiscards = undefined;
              sessionStorage.clear();
              controller.recoveredDraft = null;
              await controller.restoreDraft();
              done({recovered: controller.recoveredDraft?.data.content || null,
                remaining: (await storage.draftEntries(key)).length});
            })().catch(error => done({error: error.stack}));
          JS
          expect(result).to eq("recovered" => (unsaved ? "Copy 3" : nil), "remaining" => (unsaved ? 1 : 0))
        end
      end
    end
  end

  it "keeps the existing retirement readable by an older tab after merging legacy digests" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const key = controller.draftPrefix() + "legacy-retirement-format";
        const old = JSON.stringify({...controller.base, content: "Older", base: controller.base});
        const retired = JSON.stringify({...controller.base, content: "Retired", base: controller.base});
        await storage.writeDraft(key, retired);
        localStorage.setItem("coplan-discarded-" + key, await controller.draftRetirement(retired));
        const transaction = IDBDatabase.prototype.transaction;
        try {
          IDBDatabase.prototype.transaction = () => { throw new DOMException("Storage unavailable", "AbortError") };
          await controller.discardTrackedDrafts([{key, raw: old}]);
        } finally { IDBDatabase.prototype.transaction = transaction }
        // An already-open tab understands the original digest/order fields.
        const marker = JSON.parse(localStorage.getItem("coplan-discarded-" + key));
        const protectedByOlderTab = marker.digest === await storage.draftDigest(retired);
        await controller.discardTrackedDrafts();
        done({protectedByOlderTab, remaining: (await storage.draftEntries(key)).length});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("protectedByOlderTab" => true, "remaining" => 0)
  end

  it "removes retired copies hidden by newer unsaved work in either backup store" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const outcomes = [];
        for (const newerInDatabase of [false, true]) {
          const key = controller.draftPrefix() + crypto.randomUUID();
          const snapshot = sequence => JSON.stringify({...controller.base, content: "Copy " + sequence,
            base: controller.base, backupOrder: {writer: key, sequence}});
          const old = snapshot(1), retired = snapshot(2), newer = snapshot(3);
          await storage.writeDraft(key, newerInDatabase ? newer : retired);
          localStorage.setItem(key, newerInDatabase ? retired : newer);
          localStorage.setItem("coplan-discarded-" + key, await controller.draftRetirement(retired));
          await controller.discardTrackedDrafts([{key, raw: old}]);
          const preserved = (await storage.draftEntries(key))[0]?.raw === newer;
          const checkpoint = localStorage.getItem(key);
          localStorage.removeItem(key);
          const indexed = (await storage.draftEntries(key))[0]?.raw;
          outcomes.push(preserved && checkpoint === (newerInDatabase ? null : newer) &&
            indexed === (newerInDatabase ? newer : undefined));
          await storage.removeDraft(key);
        }
        done(outcomes);
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq([ true, true ])
  end

  it "preserves later writes when wall-clock time moves backwards" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const key = "coplan-test-clock-" + crypto.randomUUID();
        const old = JSON.stringify({content: "Recovered", savedAt: 200, backupOrder: {writer: key, sequence: 1}});
        const newer = JSON.stringify({content: "Later edit", savedAt: 100, backupOrder: {writer: key, sequence: 2}});
        await storage.writeDraft(key, newer);
        await storage.removeDraft(key, old);
        const retained = (await storage.draftEntries(key))[0]?.raw === newer;
        const legacy = JSON.stringify({content: "Legacy later edit", savedAt: 50});
        await storage.writeDraft(key, legacy);
        await storage.removeDraft(key, old);
        const legacyRetained = (await storage.draftEntries(key))[0]?.raw === legacy;
        await storage.removeDraft(key);
        done({retained, legacyRetained});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("retained" => true, "legacyRetained" => true)
  end

  it "keeps distinct equal-time legacy backups and orders new backups by writer sequence" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const key = "coplan-test-equal-time-" + crypto.randomUUID();
        const old = JSON.stringify({content: "IndexedDB copy", savedAt: 1});
        const checkpoint = JSON.stringify({content: "Checkpoint copy", savedAt: 1});
        await storage.writeDraft(key, old);
        localStorage.setItem(key, checkpoint);
        const legacy = await storage.draftEntries(key);
        const older = JSON.stringify({...JSON.parse(old), backupOrder: {writer: key, sequence: 1}});
        const newer = JSON.stringify({...JSON.parse(checkpoint), backupOrder: {writer: key, sequence: 2}});
        await storage.writeDraft(key, older);
        localStorage.setItem(key, newer);
        const ordered = await storage.draftEntries(key);
        await storage.removeDraft(key);
        done({legacy: legacy.map(item => JSON.parse(item.raw).content), review: legacy.every(item => item.ambiguous),
          ordered: ordered.map(item => JSON.parse(item.raw).content)});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("legacy" => [ "Checkpoint copy", "IndexedDB copy" ], "review" => true, "ordered" => [ "Checkpoint copy" ])
  end

  it "retains retirement intent until checkpoint deletion also succeeds" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const key = controller.draftPrefix() + "unavailable-checkpoint";
        const raw = JSON.stringify({...controller.base, content: "Retired checkpoint", base: controller.base});
        await storage.writeDraft(key, raw);
        localStorage.setItem(key, raw);
        controller.recoveredDraft = {key, raw};
        const remove = Storage.prototype.removeItem;
        Storage.prototype.removeItem = function(item) {
          if (this === localStorage && item === key) throw new DOMException("Storage unavailable", "SecurityError");
          return remove.call(this, item);
        };
        await controller.clearDraft();
        const remembered = controller.discardedDraftKeys().includes(key);
        Storage.prototype.removeItem = remove;
        controller.recoveredDraft = null;
        controller.pendingDiscards = undefined;
        await controller.restoreDraft();
        done({remembered, resurrected: !!controller.recoveredDraft, removed: localStorage.getItem(key) === null});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("remembered" => true, "resurrected" => false, "removed" => true)
  end

  it "does not create retirement records for unused backup slots" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const original = IDBDatabase.prototype.transaction;
        IDBDatabase.prototype.transaction = () => { throw new DOMException("Unavailable", "AbortError") };
        const token = controller.token;
        for (let i = 0; i < 20; i++) await controller.persistDraft();
        IDBDatabase.prototype.transaction = original;
        done({markers: controller.discardedDraftKeys().length, unchanged: token === controller.token});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("markers" => 0, "unchanged" => true)
  end

  it "preserves legacy consent in lifecycle backups while retirement metadata loads", browser_sync: :manual do
    result = page.evaluate_async_script(<<~'JS')
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const content = "# Unconfirmed legacy content";
        const legacyRaw = JSON.stringify({content, revision: 1});
        const raw = JSON.stringify({...controller.base, content, base: controller.base, reviewRequired: true, savedAt: 1,
          legacySource: {key: `coplan-editor-draft-${controller.planIdValue}`, raw: legacyRaw}});
        await storage.writeDraft(controller.draftPrefix() + "recover", raw);
        const retirement = controller.draftRetirement.bind(controller);
        let release, entered;
        const gate = new Promise(resolve => release = resolve), started = new Promise(resolve => entered = resolve);
        controller.draftRetirement = async raw => {
          if (raw === legacyRaw) { entered(); await gate; }
          return retirement(raw);
        };
        const restoring = controller.restoreDraft();
        await started;
        controller.beforeUnload({preventDefault() {}});
        await controller.persistDraft();
        const entries = await storage.draftEntries(controller.draftPrefix());
        const copies = entries.map(entry => JSON.parse(entry.raw)).filter(data => data.content === content);
        controller.active = false;
        release();
        await restoring;
        controller.active = true;
        done({retained: copies.length > 0, consent: copies.every(data => data.reviewRequired === true),
          source: copies.every(data => data.legacySource?.raw === legacyRaw)});
      })().catch(error => done({failure: error.stack}));
    JS
    expect(result).to eq("retained" => true, "consent" => true, "source" => true)
    expect(plan.reload.current_content).to eq("# Large backup\n\nSaved content")
  end

  it "opens a legacy draft after a durable small checkpoint when IndexedDB fails" do
    result = page.evaluate_async_script(<<~'JS')
      const done = arguments[0];
      (async () => {
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const content = "# Current small draft\n\nUnsaved Café 雪";
        controller.updateEditors(content);
        controller.textareaTarget.value = content;
        controller.inputOrigins.record(content, "human");
        controller.blocked = true;
        const legacy = "# Legacy\n\nOlder content";
        controller.legacyDraft = {key: `coplan-editor-draft-${controller.planIdValue}`,
          raw: JSON.stringify({content: legacy, revision: 1}), data: {content: legacy, revision: 1}};
        const key = controller.draftKey();
        const original = IDBDatabase.prototype.transaction;
        try {
          IDBDatabase.prototype.transaction = () => { throw new DOMException("Unavailable", "AbortError") };
          await controller.reviewLegacyDraft({currentTarget: document.createElement("button")});
          const backup = JSON.parse(localStorage.getItem(key));
          done({opened: controller.richEditor.content() === legacy, preserved: backup?.content === content,
            basePreserved: backup?.base.content === controller.base.content, requiresConsent: controller.blocked});
        } finally { IDBDatabase.prototype.transaction = original; }
      })().catch(error => done({failure: error.stack}));
    JS
    expect(result).to eq("opened" => true, "preserved" => true, "basePreserved" => true, "requiresConsent" => true)
    expect(plan.reload.current_content).to eq("# Large backup\n\nSaved content")
  end

  it "keeps current edits when backup fails before opening a legacy draft" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const content = "# Current large draft\\n\\n" + "x".repeat(150000);
        controller.updateEditors(content);
        controller.textareaTarget.value = content;
        controller.inputOrigins.record(content, "human");
        controller.blocked = true;
        controller.legacyDraft = {key: `coplan-editor-draft-${controller.planIdValue}`,
          raw: JSON.stringify({content: "Older legacy draft", revision: 1}), data: {content: "Older legacy draft", revision: 1}};
        const token = controller.token;
        const original = IDBDatabase.prototype.transaction, originalSet = Storage.prototype.setItem;
        Storage.prototype.setItem = function(key, value) {
          if (key.startsWith("coplan-rich-draft-")) throw new DOMException("Full", "QuotaExceededError");
          return originalSet.call(this, key, value);
        };
        IDBDatabase.prototype.transaction = () => { throw new DOMException("Unavailable", "AbortError") };
        await controller.reviewLegacyDraft({currentTarget: document.createElement("button")});
        IDBDatabase.prototype.transaction = original;
        Storage.prototype.setItem = originalSet;
        done({preserved: controller.richEditor.content() === content, sameSlot: controller.token === token, backupFailed: controller.backupError});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("preserved" => true, "sameSlot" => true, "backupFailed" => true)
  end

  it "ignores missing or malformed recovery checkpoints" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const prefix = controller.draftPrefix();
        for (const [name, raw] of [["null", "null"], ["object", "{}"], ["number", "42"]]) localStorage.setItem(prefix + name, raw);
        await controller.restoreDraft();
        done({recovered: !!controller.recoveredDraft, preserved: controller.textareaTarget.value === controller.base.content});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("recovered" => false, "preserved" => true)
  end

  it "releases payloads across retired slots while IndexedDB is stalled", browser_sync: :manual do
    page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const prefix = "coplan-test-retired-slots-" + crypto.randomUUID();
        const original = IDBDatabase.prototype.transaction;
        window.holdRetiredSlots = true;
        window.retiredSlotRefs = [];
        const pending = [], keys = [];
        IDBDatabase.prototype.transaction = function(...args) {
          const transaction = original.apply(this, args);
          if (window.holdRetiredSlots && args[1] === "readwrite") {
            const keepAlive = () => {
              try { transaction.objectStore("drafts").get(prefix).onsuccess = () => { if (window.holdRetiredSlots) keepAlive() } } catch {}
            };
            keepAlive();
          }
          return transaction;
        };
        for (let i = 0; i < 20; i++) {
          const key = prefix + i, raw = new String(String(i) + "x".repeat(256000));
          keys.push(key);
          window.retiredSlotRefs.push(new WeakRef(raw));
          pending.push(storage.writeDraft(key, raw).catch(() => {}));
          await new Promise(resolve => setTimeout(resolve, 0));
          pending.push(storage.removeDraft(key));
        }
        window.releaseRetiredSlots = async () => {
          window.holdRetiredSlots = false;
          await Promise.allSettled(pending);
          IDBDatabase.prototype.transaction = original;
          await Promise.all(keys.map(key => storage.removeDraft(key)));
        };
        done();
      })().catch(error => done(error.stack));
    JS
    page.driver.browser.execute_cdp("HeapProfiler.collectGarbage")
    expect(page.evaluate_script("window.retiredSlotRefs.filter(ref => ref.deref()).length")).to be <= 2
  ensure
    page.evaluate_async_script("const done = arguments[0]; window.releaseRetiredSlots?.().then(done, done)")
  end

  it "retains the latest synchronous checkpoint when asynchronous backups cannot finish" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const key = "coplan-test-shutdown-" + crypto.randomUUID();
        const original = IDBDatabase.prototype.transaction;
        IDBDatabase.prototype.transaction = () => { throw new DOMException("Page closed", "AbortError") };
        const older = JSON.stringify({content: "First draft", savedAt: 1});
        const latest = JSON.stringify({content: "Latest Café 雪 draft", savedAt: 2});
        const pending = [storage.writeDraft(key, older), storage.writeDraft(key, latest)];
        const synchronous = localStorage.getItem(key) === latest;
        await Promise.allSettled(pending);
        IDBDatabase.prototype.transaction = original;
        const recovered = (await storage.draftEntries(key))[0]?.raw;
        await storage.removeDraft(key);
        done({synchronous, recovered: recovered === latest});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("synchronous" => true, "recovered" => true)
  end

  it "waits for a durable offline backup before in-app navigation" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        controller.blocked = true;
        let content = "# Offline draft\\n\\n" + "雪x".repeat(100000);
        controller.snapshot = () => ({content, title: "Offline draft", tags: ""});
        const original = IDBDatabase.prototype.transaction, put = IDBObjectStore.prototype.put, turbo = window.Turbo;
        let holding = true, entered, navigated, prevented = false, visited = false, completed, durableAtNavigation;
        const started = new Promise(resolve => entered = resolve);
        const navigation = new Promise(resolve => navigated = resolve);
        IDBDatabase.prototype.transaction = function(...args) {
          const transaction = original.apply(this, args);
          if (holding && args[1] === "readwrite") {
            entered();
            const keepAlive = () => {
              transaction.objectStore("drafts").get(controller.draftKey()).onsuccess = () => { if (holding) keepAlive() };
            };
            keepAlive();
          }
          return transaction;
        };
        IDBObjectStore.prototype.put = function(raw, key) {
          if (key === controller.draftKey()) this.transaction.addEventListener("complete", () => completed = JSON.parse(raw).content);
          return put.call(this, raw, key);
        };
        window.Turbo = {...turbo, visit: () => { visited = true; durableAtNavigation = completed === content; navigated() }};
        try {
          controller.beforeVisit({detail: {url: "/"}, preventDefault: () => prevented = true});
          if (!prevented) { done({waited: false}); return }
          await Promise.race([started, new Promise(resolve => setTimeout(resolve, 500))]);
          const waited = prevented && !visited;
          content += "\\nReconciled while backing up.";
          controller.persistDraft();
          holding = false;
          await Promise.race([navigation, new Promise(resolve => setTimeout(resolve, 1500))]);
          const storage = await import("coplan/draft_storage");
          const saved = (await storage.draftEntries(controller.draftPrefix())).find(item => item.key === controller.draftKey());
          done({waited, visited, durableAtNavigation, exact: saved && JSON.parse(saved.raw).content === content});
        } finally { holding = false; IDBDatabase.prototype.transaction = original; IDBObjectStore.prototype.put = put; window.Turbo = turbo }
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("waited" => true, "visited" => true, "durableAtNavigation" => true, "exact" => true)
  end

  it "remembers a discarded reload draft until failed deletion can be retried" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const key = controller.draftPrefix() + "reload-token";
        await storage.writeDraft(key, JSON.stringify({content: "Discarded edit", revision: 1, savedAt: Date.now()}));
        sessionStorage.setItem(controller.tabDraftKey(), JSON.stringify([key]));
        const original = IDBDatabase.prototype.transaction, entries = performance.getEntriesByType;
        IDBDatabase.prototype.transaction = function(...args) {
          if (args[1] === "readwrite") throw new DOMException("Storage unavailable", "QuotaExceededError");
          return original.apply(this, args);
        };
        performance.getEntriesByType = () => [{type: "reload", name: location.href}];
        window.__coplanEditorReloadHandled = null;
        await controller.discardDraftOnReload();
        const tracked = controller.tabDraftKeys().includes(key);
        // A new controller must also suppress the discarded backup while
        // storage is still failing, using the persisted discard intent.
        controller.pendingDiscards = undefined;
        sessionStorage.removeItem(controller.tabDraftKey() + "-discarded");
        await controller.restoreDraft();
        const suppressed = !controller.recoveredDraft;
        IDBDatabase.prototype.transaction = original;
        performance.getEntriesByType = entries;
        await controller.persistDraft();
        const remaining = await storage.draftEntries(controller.draftPrefix());
        done({tracked, suppressed, cleared: !remaining.some(item => item.key === key),
          forgotten: !controller.tabDraftKeys().includes(key)});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("tracked" => true, "suppressed" => true, "cleared" => true, "forgotten" => true)
  end

  it "coalesces pending backups behind slow storage while preserving deletion order" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const key = "coplan-test-queue-" + crypto.randomUUID();
        const originalTransaction = IDBDatabase.prototype.transaction;
        const originalPut = IDBObjectStore.prototype.put;
        const written = [];
        let holding = true, entered;
        const started = new Promise(resolve => entered = resolve);
        IDBDatabase.prototype.transaction = function(...args) {
          const transaction = originalTransaction.apply(this, args);
          if (holding && args[1] === "readwrite") {
            const keepAlive = () => {
              transaction.objectStore("drafts").get(key).onsuccess = () => { if (holding) keepAlive() };
            };
            keepAlive();
          }
          return transaction;
        };
        IDBObjectStore.prototype.put = function(value, storedKey) {
          if (storedKey === key) { written.push(value); entered() }
          return originalPut.call(this, value, storedKey);
        };
        try {
          const pending = [storage.writeDraft(key, "first")];
          await started;
          for (let i = 0; i < 40; i++) pending.push(storage.writeDraft(key, "pending-" + i));
          pending.push(storage.removeDraft(key));
          pending.push(storage.writeDraft(key, "after-delete-old"));
          pending.push(storage.writeDraft(key, "after-delete-new"));
          holding = false;
          await Promise.allSettled(pending);
          const entries = await storage.draftEntries(key);
          await storage.removeDraft(key);
          done({written, retained: entries[0]?.raw});
        } finally {
          holding = false;
          IDBDatabase.prototype.transaction = originalTransaction;
          IDBObjectStore.prototype.put = originalPut;
        }
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("written" => [ "first", "after-delete-new" ], "retained" => "after-delete-new")
  end

  it "reopens the database after an unexpected close" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const key = "coplan-test-close-" + crypto.randomUUID();
        const original = IDBDatabase.prototype.transaction;
        let connection;
        IDBDatabase.prototype.transaction = function(...args) { connection = this; return original.apply(this, args) };
        try {
          await storage.writeDraft(key, "before-close");
          const closed = connection;
          closed.close();
          // Browsers dispatch close after an unexpected storage shutdown.
          closed.dispatchEvent(new Event("close"));
          await storage.writeDraft(key, "after-close");
          const entries = await storage.draftEntries(key);
          await storage.removeDraft(key);
          done({reopened: connection !== closed, retained: entries[0]?.raw});
        } finally { IDBDatabase.prototype.transaction = original }
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("reopened" => true, "retained" => "after-close")
  end

  it "releases superseded payloads while storage is stalled", browser_sync: :manual do
    page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const key = "coplan-test-retention-" + crypto.randomUUID();
        const original = IDBDatabase.prototype.transaction;
        window.holdBackups = true;
        window.backupRefs = [];
        window.backupWrites = [];
        let entered;
        const started = new Promise(resolve => entered = resolve);
        IDBDatabase.prototype.transaction = function(...args) {
          const transaction = original.apply(this, args);
          if (window.holdBackups && args[1] === "readwrite") {
            entered();
            const keepAlive = () => {
              transaction.objectStore("drafts").get(key).onsuccess = () => { if (window.holdBackups) keepAlive() };
            };
            keepAlive();
          }
          return transaction;
        };
        const queue = index => {
          // Box strings only so WeakRef can observe retention. They have the
          // same length and pass through the same large-payload queue path.
          const raw = new String(String(index) + "x".repeat(256000));
          window.backupRefs.push(new WeakRef(raw));
          window.backupWrites.push(storage.writeDraft(key, raw));
        };
        queue(0);
        await started;
        for (let i = 1; i <= 40; i++) queue(i);
        window.releaseBackups = async () => {
          window.holdBackups = false;
          await Promise.allSettled(window.backupWrites);
          IDBDatabase.prototype.transaction = original;
          await storage.removeDraft(key);
        };
        done();
      })().catch(error => done(error.stack));
    JS
    page.driver.browser.execute_cdp("HeapProfiler.collectGarbage")
    retained = page.evaluate_script("window.backupRefs.filter(ref => ref.deref()).length")
    expect(retained).to be <= 2
  ensure
    page.evaluate_async_script("const done = arguments[0]; window.releaseBackups?.().then(done, done)")
  end

  %w[discardDraft discardChanges].each do |action|
    it "remembers #{action} across controllers when deletion fails" do
      result = page.evaluate_async_script(<<~JS, action)
        const action = arguments[0], done = arguments[1];
        (async () => {
          const storage = await import("coplan/draft_storage");
          const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
          const raw = JSON.stringify({...controller.base, content: "Discarded copy", base: controller.base, savedAt: Date.now(), backupOrder: {writer: "fixture", sequence: 2}});
          const recovered = {key: controller.draftPrefix() + "discarded-copy", raw};
          const legacy = {key: `coplan-editor-draft-${controller.planIdValue}`, raw};
          const older = JSON.stringify({...JSON.parse(raw), content: "Older shadowed copy", savedAt: JSON.parse(raw).savedAt - 1, backupOrder: {writer: "fixture", sequence: 1}});
          await storage.writeDraft(recovered.key, older);
          localStorage.setItem(recovered.key, raw);
          await storage.writeDraft(legacy.key, raw);
          controller.recoveredDraft = recovered;
          controller.legacySource = legacy;
          controller.refresh = async () => {};
          const original = IDBDatabase.prototype.transaction;
          IDBDatabase.prototype.transaction = function(...args) {
            if (args[1] === "readwrite") throw new DOMException("Storage unavailable", "QuotaExceededError");
            return original.apply(this, args);
          };
          await controller[action]();
          const referencesCleared = !controller.recoveredDraft && !controller.legacySource;
          controller.pendingDiscards = undefined;
          controller.recoveredDraft = null;
          controller.legacySource = null;
          sessionStorage.removeItem(controller.tabDraftKey() + "-discarded");
          await controller.restoreDraft();
          const suppressed = !controller.recoveredDraft && !controller.legacyDraft;
          IDBDatabase.prototype.transaction = original;
          await controller.persistDraft();
          const left = await storage.draftEntries(recovered.key);
          const old = await storage.draftEntries(legacy.key);
          done({suppressed, referencesCleared, cleared: !left.length && !old.length, remembered: controller.discardedDraftKeys().length});
        })().catch(error => done({error: error.stack}));
      JS
      expect(result).to eq("suppressed" => true, "referencesCleared" => true, "cleared" => true, "remembered" => 0)
    end
  end

  it "preserves another tab's newer copy when explicitly discarding a recovered draft" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const key = controller.draftPrefix() + "other-tab";
        const old = JSON.stringify({content: "Old copy", savedAt: 1});
        const newer = JSON.stringify({content: "Newer copy", savedAt: 2});
        controller.recoveredDraft = {key, raw: old};
        controller.refresh = async () => {};
        await storage.writeDraft(key, newer);
        await controller.discardDraft();
        const stored = (await storage.draftEntries(key))[0];
        done({preserved: stored?.raw === newer, remembered: controller.discardedDraftKeys().length});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("preserved" => true, "remembered" => 0)
  end

  it "recovers a newer checkpoint while obsolete discard cleanup cannot access IndexedDB" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const key = controller.draftPrefix() + "newer-checkpoint";
        const old = JSON.stringify({...controller.base, content: "Discarded copy", base: controller.base, savedAt: 1});
        const newer = JSON.stringify({...controller.base, content: "Newer surviving copy", base: controller.base, savedAt: 2});
        await storage.writeDraft(key, old);
        const original = IDBDatabase.prototype.transaction;
        IDBDatabase.prototype.transaction = () => { throw new DOMException("Storage unavailable", "QuotaExceededError") };
        await controller.discardTrackedDrafts([{key, raw: old}]);
        localStorage.setItem(key, newer);
        controller.pendingDiscards = undefined;
        sessionStorage.removeItem(controller.tabDraftKey() + "-discarded");
        await controller.restoreDraft();
        const recovered = controller.recoveredDraft?.data.content;
        IDBDatabase.prototype.transaction = original;
        await storage.removeDraft(key);
        done({recovered});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("recovered" => "Newer surviving copy")
  end

  it "cleans recovered and legacy copies even when IndexedDB is unavailable" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const recovered = {key: controller.draftPrefix() + "recovered", raw: "recovered draft"};
        const legacy = {key: `coplan-editor-draft-${controller.planIdValue}`, raw: "legacy draft"};
        controller.recoveredDraft = recovered;
        controller.legacySource = legacy;
        localStorage.setItem(recovered.key, recovered.raw);
        localStorage.setItem(legacy.key, legacy.raw);
        IDBDatabase.prototype.transaction = () => { throw new DOMException("Storage unavailable", "QuotaExceededError") };
        await controller.clearDraft();
        done({recovered: localStorage.getItem(recovered.key), legacy: localStorage.getItem(legacy.key)});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("recovered" => nil, "legacy" => nil)
  end

  it "retries failed cleanup of a recovered draft on the next clean save" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        const recovered = {key: controller.draftPrefix() + "previous-token", raw: JSON.stringify({content: "Discarded edit", savedAt: Date.now()})};
        await storage.writeDraft(recovered.key, recovered.raw);
        controller.recoveredDraft = recovered;
        sessionStorage.setItem(controller.tabDraftKey(), JSON.stringify([recovered.key]));
        const original = IDBDatabase.prototype.transaction;
        IDBDatabase.prototype.transaction = () => { throw new DOMException("Storage unavailable", "QuotaExceededError") };
        await controller.clearDraft();
        const retryRetained = controller.recoveredDraft === recovered && controller.tabDraftKeys().includes(recovered.key);
        IDBDatabase.prototype.transaction = original;
        // A clean save and disconnect both use persistDraft to retire backups.
        await controller.persistDraft();
        const entries = await storage.draftEntries(controller.draftPrefix());
        done({retryRetained, cleared: !entries.some(entry => entry.key === recovered.key),
          forgotten: !controller.recoveredDraft && !controller.tabDraftKeys().includes(recovered.key)});
      })().catch(error => done({failure: error.message}));
    JS
    expect(result).to eq("retryRetained" => true, "cleared" => true, "forgotten" => true)
  end

  it "releases local-only retirement markers but remembers an earlier IndexedDB write" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
        controller.snapshot = () => ({...controller.base, content: "Local edit"});
        const original = IDBDatabase.prototype.transaction;
        const indexed = controller.draftKey();
        await controller.persistDraft();
        try {
          IDBDatabase.prototype.transaction = () => { throw new DOMException("Unavailable", "QuotaExceededError") };
          await controller.persistDraft();
          await controller.clearDraft();
          const keys = [];
          for (let i = 0; i < 5; i++) {
            keys.push(controller.draftKey());
            if (!await controller.persistDraft()) throw new Error("Local backup failed");
            await controller.clearDraft();
          }
          const pending = controller.discardedDraftKeys();
          return {retained: pending.includes(indexed), leaked: keys.filter(key =>
            pending.includes(key) || controller.tabDraftKeys().includes(key) || localStorage.getItem(key)).length};
        } finally {
          IDBDatabase.prototype.transaction = original;
          await controller.discardTrackedDrafts();
        }
      })().then(done, error => done({failure: error.message}));
    JS
    expect(result).to eq("retained" => true, "leaked" => 0)
  end

  it "backs up large drafts locally when IndexedDB fails without reviving retired drafts" do
    result = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        const storage = await import("coplan/draft_storage");
        const key = "fallback-" + crypto.randomUUID();
        const raw = JSON.stringify({content: "雪".repeat(140000), backupOrder: {writer: key, sequence: 1}});
        const original = IDBDatabase.prototype.transaction;
        try {
          IDBDatabase.prototype.transaction = () => { throw new DOMException("Storage full", "QuotaExceededError") };
          await storage.writeDraft(key, raw);
          const saved = localStorage.getItem(key) === raw;
          let remove;
          const started = new Promise(resolve => { remove = resolve });
          IDBDatabase.prototype.transaction = () => {
            remove();
            throw new DOMException("Storage full", "QuotaExceededError");
          };
          const retiring = storage.writeDraft(key, raw);
          await started;
          const removal = storage.removeDraft(key);
          await Promise.allSettled([retiring, removal]);
          const retired = localStorage.getItem(key) === null;
          const pending = storage.writeDraft(key, raw);
          const conditional = storage.removeDraft(key, raw);
          await Promise.allSettled([pending, conditional]);
          const removed = localStorage.getItem(key) === null;
          const newer = JSON.stringify({content: "newer", backupOrder: {writer: key, sequence: 2}});
          const stale = storage.writeDraft(key, raw);
          storage.checkpointDraft(key, newer);
          await Promise.allSettled([stale]);
          const preserved = localStorage.getItem(key) === newer;
          const latest = JSON.stringify({content: "雪".repeat(140000), backupOrder: {writer: key, sequence: 3}});
          const writing = storage.writeDraft(key, latest);
          await Promise.allSettled([writing, storage.removeDraft(key, newer)]);
          return {saved, retired, removed, preserved, latest: localStorage.getItem(key) === latest};
        } finally {
          IDBDatabase.prototype.transaction = original;
          localStorage.removeItem(key);
        }
      })().then(done, error => done({error: error.message}));
    JS
    expect(result).to eq("saved" => true, "retired" => true, "removed" => true, "preserved" => true, "latest" => true)
  end

  it "explains backup failures without preventing a server save" do
    page.execute_script(<<~JS)
      const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("form.document-editor"), "coplan--editor");
      controller.scheduleSave = () => {};
      IDBDatabase.prototype.transaction = () => { throw new DOMException("Storage full", "QuotaExceededError") };
      const set = Storage.prototype.setItem;
      Storage.prototype.setItem = function(key, value) {
        if (this === localStorage && key === controller.draftKey()) throw new DOMException("Storage full", "QuotaExceededError");
        return set.call(this, key, value);
      };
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
        const set = Storage.prototype.setItem;
        Storage.prototype.setItem = function(key, value) {
          if (this === localStorage && key === controller.draftKey()) throw new DOMException("Storage full", "QuotaExceededError");
          return set.call(this, key, value);
        };
        await controller.persistDraft();
        done({conflict: controller.errorTarget.textContent, state: controller.statusTarget.dataset.state});
      })().catch(error => done({error: error.stack}));
    JS
    expect(result).to eq("conflict" => "Review the overlapping edits", "state" => "conflict")
    expect(page).to have_css('[data-coplan--editor-target="backupNotice"]', text: "Browser storage unavailable")
  end
end
