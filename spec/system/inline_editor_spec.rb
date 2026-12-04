require "rails_helper"

RSpec.describe "Inline plan editing", type: :system do
  # These examples configure their own catalog. Seeded reference data must
  # not determine their fixtures or the order in which they pass.
  before { Coplan::PlanType.delete_all }

  let(:author) { create(:coplan_user, email: "inline-editor@example.com") }
  let(:content) { "# A plan\n\nFirst paragraph.\n\nSecond paragraph.\n" }
  let(:plan) do
    Coplan::Plans::Create.call(title: "Inline plan", content: content, user: author,
      visibility: "draft", actor_type: "human")
  end

  before do
    visit sign_in_path
    fill_in "Email address", with: author.email
    click_button "Sign In"
    expect(page).to have_current_path(root_path)
    visit plan_page_path(plan)
  end

  it "edits and saves the document without navigating away" do
    original_path = current_path
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    expect(page).to have_current_path(original_path)
    expect(page).to have_no_button("Revert unsaved changes")
    expect(page).to have_no_button("Discard changes and close")
    expect(page).to have_css("[data-coplan--inline-editor-target='reader'][hidden]", visible: :all)
    page.execute_script('window.inlineTitleBeforeSave = document.querySelector(".inline-editor .ProseMirror > h1:first-child")')
    expect(page).to have_css(".inline-editor button.document-editor__close-inline > .document-editor__save-status", count: 1, visible: :all)
    expect(page).to have_css("#coplan-inline-save-announcement[role='status'][aria-live='polite']", visible: :all)
    close_width = find(".inline-editor button.document-editor__close-inline").rect.width

    find(".inline-editor .ProseMirror p", text: "Second paragraph.").click
    page.driver.browser.action.send_keys(" Added inline.").perform
    expect(page).to have_css(".inline-editor .ProseMirror", text: "Added inline.")
    expect(page).to have_css(".document-editor__save-status[data-state='saved']", visible: :all, wait: 15)
    expect(find(".inline-editor button.document-editor__close-inline")["title"]).to include("All changes saved")
    expect(page).to have_css("#plan-header .page-header__byline", text: /\bv2\b/)
    expect(page.evaluate_script('window.inlineTitleBeforeSave === document.querySelector(".inline-editor .ProseMirror > h1:first-child")')).to be(true)
    expect(find(".inline-editor button.document-editor__close-inline").rect.width).to eq(close_width)
    find(".inline-editor").click_button "Done editing"

    expect(page).to have_css("#plan-content-body", text: "Added inline.", wait: 15)
    expect(page).to have_current_path(original_path)
    expect(plan.reload.current_content).to include("Added inline.")
    expect(page).to have_no_css(".inline-editor form.document-editor", wait: 10)
    expect(page).to have_css("#plan-header .page-header__byline", text: /\bv2\b/)
  end

  it "uses the toolbar Done control to leave inline editing without a blank page" do
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    within("#plan-toolbar") { click_link "Done" }

    expect(page).to have_css("#plan-content-body", text: "First paragraph.", wait: 15)
    expect(page).to have_no_css(".inline-editor form.document-editor", wait: 10)
    expect(page).to have_current_path(plan_page_path(plan))
  end

  it "opens legacy edit links inline and keeps all three editing modes" do
    visit plan_legacy_edit_page_path(plan)

    expect(page).to have_current_path(plan_page_path(plan, edit: 1), wait: 15)
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    within(".inline-editor") do
      click_button "Raw"
      expect(page).to have_css('.document-editor[data-mode="markdown"] [aria-label="Markdown source"]')
      click_button "Dual"
      expect(page).to have_css('.document-editor[data-mode="dual"] [aria-label="Markdown source"]')
      expect(page).to have_css('.document-editor[data-mode="dual"] [aria-label="Document body"]')
      click_button "Editor"
      click_button "Done editing"
    end
    expect(page).to have_current_path(plan_page_path(plan), wait: 15)
  end

  it "closes a presentation's auto-opened inline editor from the toolbar" do
    type = create(:plan_type, name: "Presentation")
    plan.update!(plan_type: type)
    visit plan_page_path(plan, edit: 1)

    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    within("#plan-toolbar") { click_link "Done" }

    expect(page).to have_css("h1#plan-title", text: "A plan", wait: 15)
    expect(page).to have_no_css(".inline-editor form.document-editor", wait: 10)
    expect(page).to have_current_path(plan_page_path(plan))
  end

  it "keeps a failed save in the icon and retries when the icon is clicked", browser_sync: :manual do
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    page.execute_script(<<~JS)
      window.originalFetch = window.fetch
      window.failedFetches = 0
      window.fetch = () => { window.failedFetches++; return Promise.reject(new TypeError('Offline')) }
      const form = document.querySelector('.inline-editor form.document-editor')
      const view = window.Stimulus.getControllerForElementAndIdentifier(form, 'coplan--editor').richEditor.view
      view.dispatch(view.state.tr.insertText(' Unsaved inline edit.', view.state.doc.content.size - 1))
    JS
    expect(page).to have_css(".inline-editor .document-editor__close-inline[data-state='error'][aria-label='Retry sync']", wait: 15)
    expect(page).to have_css(".inline-editor .editor__conflict[hidden]", visible: :all)
    expect(page).to have_css(".inline-editor .document-editor__save-error", visible: true)
    expect(page).to have_css(".inline-editor .ProseMirror", text: "Unsaved inline edit.")
    failed_before_retry = page.evaluate_script("window.failedFetches")
    find(".inline-editor .document-editor__close-inline[data-state='error']").click
    Selenium::WebDriver::Wait.new(timeout: 5).until do
      page.evaluate_script("window.failedFetches") > failed_before_retry &&
        page.has_css?(".inline-editor .document-editor__close-inline[data-state='error']")
    end

    page.execute_script(<<~JS)
      window.retryWasGated = false
      window.fetch = (url, options) => {
        if (!window.retryWasGated && options?.method === 'GET') {
          window.retryWasGated = true
          return new Promise(resolve => { window.releaseRetry = () => resolve(window.originalFetch(url, options)) })
        }
        return window.originalFetch(url, options)
      }
    JS
    find(".inline-editor .document-editor__close-inline[data-state='error']").click
    expect(page).to have_css(".inline-editor .document-editor__close-inline[data-state='saving'][disabled]")
    expect(page).to have_css(".inline-editor .document-editor__save-spinner", visible: true)
    page.execute_script("window.releaseRetry()")
    expect(page).to have_css(".inline-editor .document-editor__save-status[data-state='saved']", visible: :all, wait: 15)
    expect(page).to have_no_css(".inline-editor .editor__conflict:not([hidden])")
    expect(plan.reload.current_content).to include("Unsaved inline edit.")
    expect(page).to have_current_path(plan_page_path(plan))
  end

  it "shows a distinct conflict icon that reloads the document" do
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    remote_content = "# New heading\n\nRemote revision.\n"
    Coplan::Plans::ReplaceContent.call(plan: plan, new_content: remote_content,
      base_revision: plan.current_revision, actor_type: "local_agent", actor_id: author.id)
    page.execute_script(<<~JS, remote_content, plan.reload.current_revision)
      const form = document.querySelector('.inline-editor form.document-editor')
      const editor = window.Stimulus.getControllerForElementAndIdentifier(form, 'coplan--editor')
      const view = editor.richEditor.view
      view.dispatch(view.state.tr.insertText(' My unsaved edit.', view.state.doc.content.size - 1))
      editor.showConflict({ content: arguments[0], title: 'Inline plan', tags: '', revision: arguments[1] }, 'Both edits change')
    JS
    expect(page).to have_css(".inline-editor .document-editor__close-inline[data-state='conflict'][aria-label='Conflict — reload document']")
    expect(page).to have_css(".inline-editor .document-editor__save-conflict", visible: true)
    expect(page).to have_css(".inline-editor .editor__conflict[hidden]", visible: :all)
    page.execute_script(<<~JS)
      const form = document.querySelector('.inline-editor form.document-editor')
      const editor = window.Stimulus.getControllerForElementAndIdentifier(form, 'coplan--editor')
      const view = editor.richEditor.view
      view.dispatch(view.state.tr.insertText(' More local text.', view.state.doc.content.size - 1))
      editor.flush(true)
    JS
    expect(page).to have_css(".inline-editor .document-editor__close-inline[data-state='conflict']")

    expect(page.evaluate_script("(() => { const event = new Event('beforeunload', { cancelable: true }); window.dispatchEvent(event); return event.defaultPrevented })()")).to eq(true)
    find(".inline-editor .document-editor__close-inline[data-state='conflict']").click

    expect(page).to have_no_css(".inline-editor form.document-editor", wait: 10)
    expect(page).to have_css("#plan-content-body", text: "Remote revision.")
    expect(page).to have_no_css("#plan-content-body", text: "First paragraph.")
    expect(page).to have_css("#plan-content-body[data-coplan--live-update-revision-value='2']")
    expect(page).to have_css("#plan-header .page-header__byline", text: /\bv2\b/)
  end

  it "allows a page reload after an inline save fails" do
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    page.execute_script(<<~JS)
      window.fetch = () => Promise.reject(new TypeError('Offline'))
      const form = document.querySelector('.inline-editor form.document-editor')
      const view = window.Stimulus.getControllerForElementAndIdentifier(form, 'coplan--editor').richEditor.view
      view.dispatch(view.state.tr.insertText(' Unsaved inline edit.', view.state.doc.content.size - 1))
    JS
    expect(page).to have_css(".inline-editor .document-editor__close-inline[data-state='error'][aria-label='Retry sync']", wait: 15)
    expect(page.evaluate_script("(() => { const event = new Event('beforeunload', { cancelable: true }); window.dispatchEvent(event); return event.defaultPrevented })()")).to eq(true)
    page.refresh

    expect(page).to have_current_path(plan_page_path(plan))
    expect(page).to have_css("#plan-content-body", text: "Second paragraph.")
    expect(page).to have_no_css("#plan-content-body", text: "Unsaved inline edit.")
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    expect(page).to have_no_css(".inline-editor .ProseMirror", text: "Unsaved inline edit.")
    expect(page).to have_css(".inline-editor [data-coplan--editor-target='draftNotice'][hidden]", visible: :all)
    expect(plan.reload.current_revision).to eq(1)

    page.execute_script(<<~JS)
      window.originalFetch = window.fetch
      window.fetch = (url, options) => options?.method === 'PATCH' ? Promise.reject(new TypeError('Offline')) : window.originalFetch(url, options)
      const form = document.querySelector('.inline-editor form.document-editor')
      const view = window.Stimulus.getControllerForElementAndIdentifier(form, 'coplan--editor').richEditor.view
      view.dispatch(view.state.tr.insertText(' New later draft.', view.state.doc.content.size - 1))
    JS
    expect(page).to have_css(".inline-editor .document-editor__close-inline[data-state='error']", wait: 15)
    page.execute_script("window.fetch = window.originalFetch; window.Turbo.visit(arguments[0])", library_page_path(author))
    expect(page).to have_current_path(library_page_path(author), wait: 10)
    page.execute_script("window.Turbo.visit(arguments[0])", plan_page_path(plan))
    expect(page).to have_current_path(plan_page_path(plan), wait: 10)
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror", text: "New later draft.", wait: 20)
  end

  it "keeps the page at the top when editing starts above the document" do
    page.execute_script("window.scrollTo(0, 0)")
    expect(page.evaluate_script("window.scrollY")).to eq(0)
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    expect(page.evaluate_script("window.scrollY")).to be <= 2
    expect(page).to have_css(".inline-editor .ProseMirror > h1:first-child", visible: true)
    find(".inline-editor").click_button "Done editing"
    expect(page).to have_no_css(".inline-editor form.document-editor", wait: 10)
    expect(page.evaluate_script("window.scrollY")).to be <= 2
  end

  it "shows one icon at a time and prevents closing during a save", browser_sync: :manual do
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    page.execute_script(<<~JS)
      const originalFetch = window.fetch
      const release = new Promise(resolve => { window.finishInlineSave = resolve })
      window.fetch = async (url, options) => {
        const response = await originalFetch(url, options)
        if (options?.method === 'PATCH') await release
        return response
      }
    JS

    find(".inline-editor .ProseMirror p", text: "Second paragraph.").click
    page.driver.browser.action.send_keys(" Saved before closing.").perform
    expect(page).to have_css(".inline-editor button.document-editor__close-inline .document-editor__save-status[data-state='saving']", wait: 10)
    expect(page).to have_css(".inline-editor button.document-editor__close-inline[disabled][aria-label='Saving document']")
    expect(page.evaluate_script("getComputedStyle(document.querySelector('.inline-editor .document-editor__close-icon')).display")).to eq("none")
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']")
    page.execute_script("window.finishInlineSave()")
    expect(page).to have_css(".inline-editor button.document-editor__close-inline[data-state='idle']:not([disabled])[aria-label='Done editing'] .document-editor__save-status[data-state='saved']", visible: :all, wait: 15)
    expect(page.evaluate_script(<<~JS)).to eq(true)
      (() => {
        const button = document.querySelector('.inline-editor .document-editor__close-inline')
        const check = button.querySelector('.document-editor__close-icon')
        return getComputedStyle(check).display !== 'none' &&
          Number(check.getAttribute('width')) >= 22 &&
          check.querySelector('path').getAttribute('d') === 'm4.5 12 5 5 10-10'
      })()
    JS
    find(".inline-editor").click_button "Done editing"
    expect(page).to have_no_css(".inline-editor form.document-editor", wait: 15)
    expect(page).to have_css("#plan-content-body", text: "Saved before closing.")
  end

  it "saves a queued edit when Done is clicked before autosave starts", browser_sync: :manual do
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    page.execute_script(<<~JS)
      const originalFetch = window.fetch
      const release = new Promise(resolve => { window.finishQueuedSave = resolve })
      window.fetch = async (url, options) => {
        const response = await originalFetch(url, options)
        if (options?.method === 'PATCH') await release
        return response
      }
      const form = document.querySelector('.inline-editor form.document-editor')
      const view = window.Stimulus.getControllerForElementAndIdentifier(form, 'coplan--editor').richEditor.view
      view.dispatch(view.state.tr.insertText(' New text.', view.state.doc.content.size - 1))
      const close = form.querySelector('.document-editor__close-inline')
      window.queuedCloseState = close.dataset.state
      window.queuedCloseLabel = close.getAttribute('aria-label')
      window.queuedSpinnerDuration = getComputedStyle(close.querySelector('.document-editor__save-spinner')).animationDuration
      window.queuedCloseIconVisible = getComputedStyle(close.querySelector('.document-editor__close-icon')).display !== 'none'
      close.click()
    JS
    expect(page.evaluate_script("window.queuedCloseState")).to eq("queued")
    expect(page.evaluate_script("window.queuedCloseLabel")).to eq("Done editing and save changes")
    expect(page.evaluate_script("window.queuedCloseIconVisible")).to eq(false)
    expect(page).to have_css(".inline-editor button.document-editor__close-inline[data-state='saving'][disabled]", wait: 10)
    unless page.evaluate_script("matchMedia('(prefers-reduced-motion: reduce)').matches")
      expect(page.evaluate_script("parseFloat(window.queuedSpinnerDuration) > parseFloat(getComputedStyle(document.querySelector('.inline-editor .document-editor__save-spinner')).animationDuration)")).to eq(true)
    end
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']")
    page.execute_script("window.finishQueuedSave()")
    expect(page).to have_no_css(".inline-editor form.document-editor", wait: 15)
    expect(plan.reload.current_content).to include("New text.")
  end

  it "keeps the caret on the same Markdown characters across inline mode switches" do
    markdown = "# A plan\n\nFirst paragraph.\n\nSecond **paragraph**.\n"
    Coplan::Plans::ReplaceContent.call(plan: plan, new_content: markdown,
      base_revision: plan.current_revision, actor_type: "human", actor_id: author.id)
    visit plan_page_path(plan)
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    page.execute_script(<<~JS)
      const node = document.querySelector('.inline-editor .ProseMirror strong').firstChild
      const range = document.createRange()
      range.setStart(node, 4)
      range.collapse(true)
      const selection = window.getSelection()
      selection.removeAllRanges()
      selection.addRange(range)
    JS

    click_button "Raw"
    expect(page.evaluate_script("window.getSelection().anchorOffset")).to eq(markdown.index("paragraph**") + 4)
    click_button "Editor"
    expect(page.evaluate_script("window.getSelection().anchorNode.textContent")).to eq("paragraph")
    expect(page.evaluate_script("window.getSelection().anchorOffset")).to eq(4)

    click_button "Raw"
    page.execute_script(<<~JS, markdown.index("First paragraph") + 6)
      const node = document.querySelector('.inline-editor .document-editor__raw .ProseMirror code').firstChild
      const range = document.createRange()
      range.setStart(node, arguments[0])
      range.collapse(true)
      const selection = window.getSelection()
      selection.removeAllRanges()
      selection.addRange(range)
    JS
    click_button "Editor"
    expect(page.evaluate_script("window.getSelection().anchorNode.textContent")).to eq("First paragraph.")
    expect(page.evaluate_script("window.getSelection().anchorOffset")).to eq(6)
  end

  it "edits the title in place" do
    visit "#{plan_page_path(plan)}?from=review#context"
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    title = find(".inline-editor .ProseMirror > h1:first-child", wait: 10)
    title.click
    select_document_title
    title.send_keys("A clearer title")
    find(".inline-editor").click_button "Done editing"

    expect(page).to have_css("#plan-content-body", text: "Second paragraph.", wait: 10)
    expect(plan.reload.title).to eq("A clearer title")
    expect(URI(page.current_url).path).to eq(plan_page_path(plan))
    expect(page.current_url).to end_with("?from=review#context")
  end

  context "when the reading view has an outline" do
    # The leading H1 is hidden in the reading view and left out of its
    # outline, so the document needs a section heading of its own.
    let(:content) { "# A plan\n\nFirst paragraph.\n\n## Details\n\nSecond paragraph.\n" }

    it "wraps long titles and offers hidden formatting controls without a visible scrollbar", :ci_boundary do
      retitle_plan(plan, "A long working title about collaborative planning and rich editing that needs to stay fully visible while someone changes it")
      visit plan_page_path(plan)
      within("#plan-toolbar") { click_link "Edit" }
      expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)

      page.execute_script("document.querySelector('.inline-editor .ProseMirror > h1:first-child').style.maxWidth = '320px'")
      expect(page.evaluate_script("document.querySelector('.inline-editor .ProseMirror > h1:first-child').getBoundingClientRect().height > parseFloat(getComputedStyle(document.querySelector('.inline-editor .ProseMirror > h1:first-child')).lineHeight) * 1.5")).to eq(true)
      expect(page.evaluate_script("document.querySelector('.inline-editor .ProseMirror > h1:first-child').scrollWidth <= document.querySelector('.inline-editor .ProseMirror > h1:first-child').clientWidth")).to eq(true)
      expect(page.evaluate_script("getComputedStyle(document.querySelector('.document-editor__format-controls')).scrollbarWidth")).to eq("none")
      page.execute_script("document.querySelector('.document-editor__format-controls').style.maxWidth = '200px'")
      expect(page).to have_css(".document-editor__more-tools", visible: true)
      # One activation advances a partial page, not necessarily the whole strip.
      # Font metrics and host controls determine how many pages are needed.
      max_clicks = page.evaluate_script("(() => { const c = document.querySelector('.document-editor__format-controls'); return Math.ceil(c.scrollWidth / (c.clientWidth * 0.7)) + 1 })()")
      max_clicks.times do
        break if page.has_css?('.document-editor__more-tools[aria-label="Earlier formatting tools"]', wait: 0)
        page.execute_script <<~JS
          window.formatToolsScrolled = new Promise(resolve => {
            document.querySelector('.document-editor__format-controls').addEventListener('scrollend', () => resolve(), {once: true})
          })
        JS
        find(".document-editor__more-tools").click
        page.evaluate_async_script("const done = arguments[0]; window.formatToolsScrolled.then(() => done())")
      end
      expect(page).to have_css('.document-editor__more-tools[aria-label="Earlier formatting tools"]', wait: 5)
      click_button "Toggle table of contents", enable_aria_label: true
      expect(page).to have_no_css(".content-nav", visible: true)
      expect(page).to have_css('.document-editor__more-tools[aria-label="Earlier formatting tools"]')
      click_button "Toggle table of contents", enable_aria_label: true
      expect(page).to have_css(".content-nav", visible: true)
    end

    it "updates the editing outline when an agent changes a heading" do
      original_path = current_path
      within("#plan-toolbar") { click_link "Edit" }
      expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
      expect(page).to have_css(".content-nav__link", text: "Details")
      expect(page).to have_no_css(".content-nav__link", text: "A plan", visible: :all)

      Coplan::Plans::ReplaceContent.call(plan: plan.reload,
        new_content: content.sub("# A plan", "# Revised plan").sub("## Details", "## Revised details"),
        base_revision: plan.current_revision, actor_type: "local_agent", actor_id: author.id)

      expect(page).to have_css(".inline-editor .ProseMirror h1", text: "Revised plan", wait: 10)
      expect(page).to have_css(".inline-editor .ProseMirror h2", text: "Revised details", wait: 10)
      expect(page).to have_css(".content-nav__link", text: "Revised details", wait: 10)
      expect(page).to have_no_css(".content-nav__link", text: "Revised plan", visible: :all)
      expect(page).to have_current_path(original_path)
    end
  end

  it "preserves long document titles" do
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror > h1:first-child", wait: 20)
    title = find(".inline-editor .ProseMirror > h1:first-child")
    title.click
    select_document_title
    title.send_keys("A" * 280)

    expect(title.text.length).to eq(280)
    expect(page).to have_css('.document-editor__save-status[data-state="saved"]', visible: :all, wait: 15)
    find(".inline-editor").click_button "Done editing"
    expect(page).to have_no_css(".inline-editor form.document-editor", wait: 10)
    expect(plan.reload.title.length).to eq(280)
  end

  it "keeps the visible passage fixed when editing starts and ends halfway down a long plan" do
    long_content = (1..80).map { |n| "Paragraph #{n} has enough words to show its position in the document." }.join("\n\n")
    Coplan::Plans::ReplaceContent.call(plan: plan, new_content: long_content,
      base_revision: plan.current_revision, actor_type: "human", actor_id: author.id)
    visit plan_page_path(plan)
    page.execute_script("document.querySelectorAll('#plan-content-body p')[40].scrollIntoView({block: 'start'})")
    expect(page).to have_css(".site-nav__plan-context--visible .site-nav__edit", visible: true)
    before = page.evaluate_script("document.querySelectorAll('#plan-content-body p')[40].getBoundingClientRect().top")

    # The nav slot animates its width after appearing. Activate the link
    # directly so Selenium's pointer movement cannot hit the shifting title.
    page.execute_script("document.querySelector('.site-nav__plan-context--visible .site-nav__edit').click()")
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    expect(page).to have_current_path(plan_page_path(plan))
    during = page.evaluate_script("Array.from(document.querySelectorAll('.inline-editor .ProseMirror p')).find(p => p.textContent.startsWith('Paragraph 41'))?.getBoundingClientRect().top")
    expect(during).to be_within(24).of(before)

    find(".inline-editor").click_button "Done editing"
    expect(page).to have_no_css(".inline-editor form.document-editor", wait: 10)
    after = page.evaluate_script("document.querySelectorAll('#plan-content-body p')[40].getBoundingClientRect().top")
    expect(after).to be_within(24).of(before)
  end

  it "navigates the outline within the editing surface" do
    sections = "# First\n\n" + (1..35).map { |n| "First section paragraph #{n}." }.join("\n\n") +
      "\n\n# Second\n\nSecond section text."
    Coplan::Plans::ReplaceContent.call(plan: plan, new_content: sections,
      base_revision: plan.current_revision, actor_type: "human", actor_id: author.id)
    visit plan_page_path(plan)
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    within(".content-nav") { click_link "Second" }

    Selenium::WebDriver::Wait.new(timeout: 5).until do
      top = page.evaluate_script("Array.from(document.querySelectorAll('.inline-editor .ProseMirror h1')).find(h => h.textContent.includes('Second')).getBoundingClientRect().top")
      top.between?(0, page.evaluate_script("window.innerHeight"))
    end
    find(".inline-editor .ProseMirror h1", text: "Second").click
    page.driver.browser.action.send_keys(:end, " updated").perform
    expect(page).to have_link("Second updated", wait: 5)
    expect(page).to have_current_path(plan_page_path(plan))
  end

  it "keeps a comment highlight and thread popover usable while editing" do
    thread = create(:comment_thread, plan: plan, created_by_user: author,
      anchor_text: "Second paragraph.")
    thread.comments.create!(author_type: "human", author_id: author.id,
      body_markdown: "Please clarify this sentence")
    visit plan_page_path(plan)
    within("#plan-toolbar") { click_link "Edit" }

    find(".inline-editor .ProseMirror p", text: "First paragraph.").click
    page.driver.browser.action.send_keys(:end, " More context.").perform
    mark = find(".inline-editor mark[data-thread-id='comment_thread_#{thread.id}']", wait: 20)
    expect(mark).to have_text("Second paragraph.")
    mark.click
    expect(page).to have_css("#comment_thread_#{thread.id}_popover:popover-open",
      text: "Please clarify this sentence")
    expect(page).to have_current_path(plan_page_path(plan))
  end

  it "keeps a comment pinned when one letter inside its quote changes" do
    thread = create(:comment_thread, plan: plan, created_by_user: author, anchor_text: "Second paragraph.")
    thread.comments.create!(author_type: "human", author_id: author.id, body_markdown: "Keep this note")
    visit plan_page_path(plan)
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    find(".inline-editor mark[data-thread-id='comment_thread_#{thread.id}']").click
    expect(page).to have_css("#comment_thread_#{thread.id}_popover:popover-open")
    page.execute_script(<<~JS)
      const form = document.querySelector('.inline-editor form.document-editor')
      const view = window.Stimulus.getControllerForElementAndIdentifier(form, 'coplan--editor').richEditor.view
      let position
      view.state.doc.descendants((node, pos) => {
        if (node.isText && node.text.includes('Second paragraph.')) position = pos + node.text.indexOf('paragraph') + 1
      })
      view.dispatch(view.state.tr.insertText('x', position, position + 1))
    JS
    expect(page).to have_css(".inline-editor mark[data-thread-id='comment_thread_#{thread.id}']", text: "Second pxragraph.", wait: 2)
    expect(page).to have_css(".document-editor__save-status[data-state='saved']", visible: :all, wait: 15)
    expect(thread.reload).not_to be_out_of_date
    expect(thread.anchor_text).to eq("Second pxragraph.")
    expect(page).to have_css(".inline-editor mark[data-thread-id='comment_thread_#{thread.id}']", text: "Second pxragraph.", wait: 5)
    expect(page).to have_css("#comment_thread_#{thread.id}[data-anchor-text='Second pxragraph.']", visible: :all, wait: 5)
    find(".inline-editor").click_button "Done editing"
    expect(page).to have_css("#plan-content-body mark[data-thread-id='comment_thread_#{thread.id}']", text: "Second pxragraph.", wait: 15)
  end

  it "keeps a quote highlighted when more than eight characters are inserted inside it", :anchor_refresh do
    thread = create(:comment_thread, plan: plan, created_by_user: author, anchor_text: "Second paragraph.")
    thread.comments.create!(author_type: "human", author_id: author.id, body_markdown: "Keep this note")
    visit plan_page_path(plan)
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor mark[data-thread-id='comment_thread_#{thread.id}']", wait: 10)

    page.execute_script(<<~JS)
      const form = document.querySelector('.inline-editor form.document-editor')
      const view = window.Stimulus.getControllerForElementAndIdentifier(form, 'coplan--editor').richEditor.view
      let position
      view.state.doc.descendants((node, pos) => {
        if (node.isText && node.text.includes('Second paragraph.')) position = pos + node.text.indexOf('paragraph')
      })
      view.dispatch(view.state.tr.insertText('asdfdsaasdf', position))
    JS

    expected_text = "Second asdfdsaasdfparagraph."
    expect(page).to have_css(".inline-editor mark[data-thread-id='comment_thread_#{thread.id}']", text: expected_text, wait: 2)
    expect(page).to have_css(".document-editor__save-status[data-state='saved']", visible: :all, wait: 15)
    expect(thread.reload).not_to be_out_of_date
    expect(thread.anchor_text).to eq(expected_text)
    expect(page).to have_css("#comment_thread_#{thread.id}[data-anchor-text='#{expected_text}']", visible: :all, wait: 10)

    page.execute_script(<<~JS)
      const form = document.querySelector('.inline-editor form.document-editor')
      const view = window.Stimulus.getControllerForElementAndIdentifier(form, 'coplan--editor').richEditor.view
      let position
      view.state.doc.descendants((node, pos) => {
        if (node.isText && node.text.includes('asdfdsaasdf')) position = pos + node.text.indexOf('asdfdsaasdf')
      })
      view.dispatch(view.state.tr.delete(position, position + 11))
      // A delayed saved-thread response can arrive after this newer edit.
      const thread = document.getElementById('comment_thread_#{thread.id}')
      thread.replaceWith(thread.cloneNode(true))
    JS
    expect(page).to have_css(".inline-editor mark[data-thread-id='comment_thread_#{thread.id}']", text: "Second paragraph.", wait: 0)
    expect(page).to have_css(".document-editor__save-status[data-state='saved']", visible: :all, wait: 15)
    expect(thread.reload).not_to be_out_of_date
    expect(thread.anchor_text).to eq("Second paragraph.")
    find(".inline-editor").click_button "Done editing"
    expect(page).to have_css("#plan-content-body mark[data-thread-id='comment_thread_#{thread.id}']", text: "Second paragraph.", wait: 15)
  end

  it "refreshes an authoritative quote while only the title has unsaved changes", :anchor_refresh, :ci_boundary do
    thread = create(:comment_thread, plan: plan, created_by_user: author, anchor_text: "Second paragraph.")
    thread.comments.create!(author_type: "human", author_id: author.id, body_markdown: "Keep this note")
    visit plan_page_path(plan)
    # Force a cold-open state response to outlast the default two-second
    # matcher timeout. The editor remains hidden until that response arrives.
    page.execute_script <<~JS
      const original = window.fetch.bind(window)
      window.fetch = async (...args) => {
        const response = await original(...args)
        if (String(args[0]).includes('/editor_state')) {
          window.fetch = original
          await new Promise(resolve => setTimeout(resolve, 3000))
        }
        return response
      }
    JS
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    selector = ".inline-editor mark[data-thread-id='comment_thread_#{thread.id}']"
    expect(page).to have_css(selector, text: "Second paragraph.")

    page.execute_script(<<~JS)
      const form = document.querySelector('.inline-editor form.document-editor')
      const controller = window.Stimulus.getControllerForElementAndIdentifier(form, 'coplan--editor')
      const view = controller.richEditor.view
      view.dispatch(view.state.tr.insertText("My unsaved title", 1, view.state.doc.firstChild.nodeSize - 1))
      controller.accept({ ...controller.base, revision: 2,
        content: controller.base.content.replace('Second paragraph.', 'A completely different reviewed passage.') })
      const thread = document.getElementById('comment_thread_#{thread.id}')
      thread.dataset.anchorText = 'A completely different reviewed passage.'
      thread.replaceWith(thread.cloneNode(true))
    JS

    expect(page).to have_css(selector, text: "A completely different reviewed passage.", wait: 0)
    expect(find('.inline-editor .ProseMirror > h1:first-child').text).to eq("My unsaved title")
  end

  it "shows an out-of-date comment without moving it to another matching passage" do
    thread = create(:comment_thread, plan: plan, created_by_user: author, anchor_text: "Second paragraph.")
    thread.comments.create!(author_type: "human", author_id: author.id, body_markdown: "Original placement")
    thread.update_columns(out_of_date: true)
    visit plan_page_path(plan)

    expect(page).to have_no_css("#plan-content-body mark[data-thread-id='comment_thread_#{thread.id}']")
    within("#plan-detached-comments") { click_button "Open discussion", exact: false, enable_aria_label: true }
    expect(page).to have_css("#comment_thread_#{thread.id}_popover:popover-open", text: "Original placement")
  end

  it "shows an open comment when an inline edit first displaces its text" do
    thread = create(:comment_thread, plan: plan, created_by_user: author, anchor_text: "Second paragraph.")
    thread.comments.create!(author_type: "human", author_id: author.id, body_markdown: "Keep this discussion visible")
    visit plan_page_path(plan)

    expect(page).to have_no_css("#plan-detached-comments", visible: true)
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    page.execute_script(<<~JS)
      const form = document.querySelector('.inline-editor form.document-editor')
      const view = window.Stimulus.getControllerForElementAndIdentifier(form, 'coplan--editor').richEditor.view
      let position
      view.state.doc.descendants((node, pos) => {
        if (node.isText && node.text.includes('Second paragraph.')) position = pos + node.text.indexOf('Second paragraph.')
      })
      view.dispatch(view.state.tr.insertText('A new ending.', position, position + 'Second paragraph.'.length))
    JS

    expect(page).to have_css(".document-editor__save-status[data-state='saved']", visible: :all, wait: 15)
    expect(thread.reload).to be_out_of_date
    expect(page).to have_css("#plan-detached-comments", visible: true, wait: 10)
    expect(page).to have_no_css("#plan-detached-comments.detached-comments--all-resolved", visible: :all)
    within("#plan-detached-comments") { click_button "Open discussion", exact: false, enable_aria_label: true }
    expect(page).to have_css("#comment_thread_#{thread.id}_popover:popover-open", text: "Keep this discussion visible")
  end

  it "keeps the editor readable when general and displaced comments are visible" do
    general = create(:comment_thread, plan: plan, created_by_user: author)
    general.comments.create!(author_type: "human", author_id: author.id, body_markdown: "Whole document feedback")
    displaced = create(:comment_thread, plan: plan, created_by_user: author, anchor_text: "Second paragraph.")
    displaced.comments.create!(author_type: "human", author_id: author.id, body_markdown: "Old passage feedback")
    displaced.update_columns(out_of_date: true)
    visit plan_page_path(plan)

    expand_plan_section("plan-general-comments")
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    widths = page.evaluate_script(<<~JS)
      (() => {
        const content = document.querySelector('.plan-layout__content').getBoundingClientRect()
        const editor = document.querySelector('.inline-editor .ProseMirror').getBoundingClientRect()
        const general = document.querySelector('#plan-general-comments').getBoundingClientRect()
        const displaced = document.querySelector('#plan-detached-comments').getBoundingClientRect()
        return [content.width, editor.width, general.width, displaced.width]
      })()
    JS
    expect(widths).to all(be > 400)
  end

  it "hides resolved comments on earlier text until resolved discussions are requested" do
    general = create(:comment_thread, plan: plan, created_by_user: author)
    general.comments.create!(author_type: "human", author_id: author.id, body_markdown: "Whole document feedback")
    general.resolve!(author)
    displaced = create(:comment_thread, plan: plan, created_by_user: author, anchor_text: "Second paragraph.")
    displaced.comments.create!(author_type: "human", author_id: author.id, body_markdown: "Old passage feedback")
    displaced.update_columns(out_of_date: true)
    displaced.resolve!(author)
    visit plan_page_path(plan)

    expect(page).to have_no_css("#plan-general-comments .document-comment", visible: true)
    expect(page).to have_no_css("#plan-detached-comments", visible: true)
    find("body").send_keys("s")
    expand_plan_section("plan-general-comments")
    within("#plan-general-comments") { select "Resolved", from: "Show" }
    expect(page).to have_css("#plan-general-comments .document-comment", visible: true)
    expect(page).to have_css("#plan-detached-comments", visible: true)

    visit plan_page_path(plan, thread: displaced.id)
    expect(page).to have_css("#plan-detached-comments", visible: true)
    expect(page).to have_css("#comment_thread_#{displaced.id}_popover:popover-open", wait: 10)
  end

  it "uses the visible editing surface for voice comment context" do
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    expect(page.evaluate_script("window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('.voice-control'), 'coplan--voice')._contentRoot().classList[0]")).to eq("ProseMirror")
  end

  it "keeps comments on table cells and Mermaid labels in their previews" do
    mixed = "# Mixed content\n\n| Name | State |\n| --- | --- |\n| Alpha | Ready |\n\n```mermaid\ngraph LR\n  A[Start] --> B[Finish]\n```\n"
    Coplan::Plans::ReplaceContent.call(plan: plan, new_content: mixed,
      base_revision: plan.current_revision, actor_type: "human", actor_id: author.id)
    table_thread = create(:comment_thread, plan: plan, created_by_user: author, anchor_text: "Ready")
    table_thread.comments.create!(author_type: "human", author_id: author.id, body_markdown: "Check state")
    diagram_thread = create(:comment_thread, plan: plan, created_by_user: author, anchor_text: "Finish")
    diagram_thread.comments.create!(author_type: "human", author_id: author.id, body_markdown: "Check destination")
    visit plan_page_path(plan)
    within("#plan-toolbar") { click_link "Edit" }

    table_mark = find(".inline-editor .document-editor__block-preview table mark[data-thread-id='comment_thread_#{table_thread.id}']", wait: 20)
    expect(table_mark).to have_text("Ready")
    expect(page).to have_css(".inline-editor .document-editor__block-preview .mermaid-diagram svg", wait: 20)
    diagram_mark = find(".inline-editor .document-editor__block-preview .mermaid-diagram mark[data-thread-id='comment_thread_#{diagram_thread.id}']", wait: 20)
    expect(diagram_mark).to have_text("Finish")
    table_mark.click
    expect(page).to have_css("#comment_thread_#{table_thread.id}_popover:popover-open", text: "Check state")
  end

  describe "selection comment action" do
    before do
      within("#plan-toolbar") { click_link "Edit" }
      expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
      page.execute_script(<<~JS)
        const editor = document.querySelector('.inline-editor .ProseMirror')
        editor.focus()
        const paragraph = Array.from(editor.querySelectorAll('p'))
          .find(p => p.textContent === 'Second paragraph.')
        const range = document.createRange()
        range.selectNodeContents(paragraph)
        const selection = window.getSelection()
        selection.removeAllRanges()
        selection.addRange(range)
        paragraph.dispatchEvent(new MouseEvent('mouseup', { bubbles: true }))
      JS
      expect(page).to have_css(".comment-popover", visible: true)
    end

    { "Backspace" => :backspace, "Delete" => :delete, "replacement typing" => "Replacement paragraph." }.each do |action, keys|
      it "clears when #{action} changes the selected text" do
        page.driver.browser.action.send_keys(keys).perform

        expect(page).to have_no_css(".inline-editor .ProseMirror", text: "Second paragraph.")
        expect(page).to have_no_css(".comment-popover", visible: true)
        if keys.is_a?(String)
          expect(page).to have_css(".inline-editor .ProseMirror", text: keys)
        end
      end
    end

    it "clears when the selected text is cut" do
      modifier = RUBY_PLATFORM.include?("darwin") ? :command : :control
      page.driver.browser.action.key_down(modifier).send_keys("x").key_up(modifier).perform

      expect(page).to have_no_css(".inline-editor .ProseMirror", text: "Second paragraph.")
      expect(page).to have_no_css(".comment-popover", visible: true)
    end

    it "clears when an arrow key collapses the selection without editing" do
      page.driver.browser.action.send_keys(:arrow_right).perform

      expect(page).to have_css(".inline-editor .ProseMirror", text: "Second paragraph.")
      expect(page).to have_no_css(".comment-popover", visible: true)
    end

    it "clears when formatting changes the document while retaining the selection" do
      modifier = RUBY_PLATFORM.include?("darwin") ? :command : :control
      page.driver.browser.action.key_down(modifier).send_keys("b").key_up(modifier).perform

      expect(page).to have_css(".inline-editor .ProseMirror strong", text: "Second paragraph.")
      expect(page.evaluate_script("window.getSelection().isCollapsed")).to be(false)
      expect(page).to have_no_css(".comment-popover", visible: true)
    end
  end

  it "anchors a new comment to selected text while editing" do
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    page.execute_script(<<~JS)
      const paragraph = Array.from(document.querySelectorAll('.inline-editor .ProseMirror p'))
        .find(p => p.textContent === 'Second paragraph.')
      const range = document.createRange()
      range.selectNodeContents(paragraph)
      const selection = window.getSelection()
      selection.removeAllRanges()
      selection.addRange(range)
      paragraph.dispatchEvent(new MouseEvent('mouseup', { bubbles: true }))
    JS
    expect(page).to have_css(".comment-popover", visible: true)
    find(".comment-popover button", text: "Comment").click
    expect(page).to have_css("#new-comment-form", visible: true)
    within("#new-comment-form") do
      fill_in "comment_thread_body_markdown", with: "Please expand this"
      click_button "Comment"
    end
    expect(page).to have_css(".inline-editor mark.anchor-highlight--open", text: "Second paragraph.", wait: 10)
    expect(Coplan::CommentThread.where(plan: plan, anchor_text: "Second paragraph.").count).to eq(1)
  end

  it "anchors a new comment selected from a table preview" do
    mixed = "# Table\n\n| Name | State |\n| --- | --- |\n| Alpha | Ready |\n"
    Coplan::Plans::ReplaceContent.call(plan: plan, new_content: mixed,
      base_revision: plan.current_revision, actor_type: "human", actor_id: author.id)
    visit plan_page_path(plan)
    within("#plan-toolbar") { click_link "Edit" }
    find(".inline-editor .document-editor__block-preview table td", text: "Ready", wait: 20)
    page.execute_script(<<~JS)
      const cell = Array.from(document.querySelectorAll('.inline-editor .document-editor__block-preview table td'))
        .find(cell => cell.textContent === 'Ready')
      const range = document.createRange()
      range.selectNodeContents(cell)
      const selection = window.getSelection()
      selection.removeAllRanges()
      selection.addRange(range)
      cell.dispatchEvent(new MouseEvent('mouseup', { bubbles: true }))
    JS
    expect(page).to have_css(".comment-popover", visible: true)
    find(".comment-popover button", text: "Comment").click
    within("#new-comment-form") do
      fill_in "comment_thread_body_markdown", with: "Confirm the state"
      click_button "Comment"
    end
    expect(page).to have_css(".inline-editor .document-editor__block-preview table mark.anchor-highlight--open", text: "Ready", wait: 10)
    expect(Coplan::CommentThread.where(plan: plan, anchor_text: "Ready").count).to eq(1)
  end

  [ "An unsaved comment edit", "" ].each do |draft|
    it "applies a remote document update while preserving a #{draft.empty? ? 'cleared' : 'changed'} comment edit" do
      thread = create(:comment_thread, plan: plan, created_by_user: author)
      create(:comment, comment_thread: thread, author_id: author.id, body_markdown: "Original comment")
      visit plan_page_path(plan)
      expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all, wait: 10)
      expand_plan_section("plan-general-comments")
      within("#plan-general-comments") { click_button "Open discussion", exact: false, enable_aria_label: true }
      within(".thread-popover:popover-open") do
        click_button "Edit", exact: true
        find("textarea[aria-label='Edit comment']").fill_in with: draft
      end

      Coplan::Plans::ReplaceContent.call(plan: plan.reload,
        new_content: content + "\nA remote document update.\n",
        base_revision: plan.current_revision, actor_type: "local_agent", actor_id: author.id)

      expect(page).to have_css("#plan-content-body", text: "A remote document update.", wait: 10)
      expect(page).to have_field("Edit comment", enable_aria_label: true, with: draft)
      expect(page).to have_no_css("#plan-stale-banner")
    end
  end

  it "keeps an anchored draft open through an unrelated update and checks the selection when posting" do
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all, wait: 10)
    comment_on_paragraph("Second paragraph.")
    within("#new-comment-form") do
      fill_in "comment_thread_body_markdown", with: "Please keep this note."
    end

    Coplan::Plans::ReplaceContent.call(plan: plan.reload,
      new_content: content.sub("First paragraph.", "Updated first paragraph."),
      base_revision: plan.current_revision, actor_type: "local_agent", actor_id: author.id)
    expect(page).to have_css("#plan-content-body", text: "Updated first paragraph.", wait: 10)
    expect(page).to have_css("#new-comment-form:popover-open textarea:focus")

    Coplan::Plans::ReplaceContent.call(plan: plan.reload,
      new_content: plan.current_content.sub("Second paragraph.", "A replacement passage."),
      base_revision: plan.current_revision, actor_type: "local_agent", actor_id: author.id)
    expect(page).to have_css("#plan-content-body", text: "A replacement passage.", wait: 10)
    within("#new-comment-form") do
      click_button "Comment"
      expect(page).to have_text("Your selection changed.")
      expect(page).to have_field("comment_thread_body_markdown", with: "Please keep this note.")
    end
    expect(plan.comment_threads).to be_empty

    page.driver.browser.action.send_keys(:escape).perform
    expect(page).to have_no_css("#new-comment-form:popover-open")
    expect(page).to have_no_css("#plan-content-body .agent-flash", wait: 10)
    comment_on_paragraph("A replacement passage.")
    within("#new-comment-form") do
      expect(page).to have_field("comment_thread_body_markdown", with: "Please keep this note.")
      click_button "Comment"
    end
    expect(page).to have_no_css("#new-comment-form:popover-open")
    expect(plan.comment_threads.reload.last).to have_attributes(anchor_text: "A replacement passage.", anchor_revision: 3)
  end

  it "keeps a conflicted draft out of a later unrelated composer" do
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all, wait: 10)
    comment_on_paragraph("First paragraph.")
    fill_in "comment_thread_body_markdown", with: "The first passage already has a draft."
    find("#plan-content-body h1").click
    expect(page).to have_no_css("#new-comment-form:popover-open")

    comment_on_paragraph("Second paragraph.")
    fill_in "comment_thread_body_markdown", with: "A draft that needs a new selection."
    updated = content.sub("Second paragraph.", "A replacement passage.") + "\nAnother unrelated paragraph.\n"
    Coplan::Plans::ReplaceContent.call(plan:, new_content: updated,
      base_revision: plan.current_revision, actor_type: "local_agent", actor_id: author.id)
    expect(page).to have_css("#plan-content-body", text: "Another unrelated paragraph.", wait: 10)
    within("#new-comment-form") do
      click_button "Comment"
      expect(page).to have_text("Your selection changed.")
    end
    page.driver.browser.action.send_keys(:escape).perform
    expect(page).to have_no_css("#new-comment-form:popover-open")
    expect(page).to have_no_css("#plan-content-body .agent-flash", wait: 10)

    comment_on_paragraph("First paragraph.")
    expect(page).to have_field("comment_thread_body_markdown", with: "The first passage already has a draft.")
    find("#plan-content-body h1").click
    comment_on_paragraph("Another unrelated paragraph.")
    expect(page).to have_field("comment_thread_body_markdown", with: "")
  end

  def comment_on_paragraph(text)
    page.execute_script(<<~JS, text)
      const paragraph = Array.from(document.querySelectorAll('#plan-content-body p'))
        .find(node => node.textContent === arguments[0]);
      const range = document.createRange();
      range.selectNodeContents(paragraph.firstChild);
      window.getSelection().removeAllRanges();
      window.getSelection().addRange(range);
      paragraph.dispatchEvent(new MouseEvent('mouseup', { bubbles: true }));
    JS
    find(".comment-popover button", text: "Comment").click
  end

  it "keeps the reading passage in place and pulses the outline for an offscreen agent edit" do
    long_content = "## Introduction\n\nOpening words.\n\n## Main section\n\n" +
      (1..75).map { |n| "Main paragraph #{n} with a stable reading position." }.join("\n\n")
    Coplan::Plans::ReplaceContent.call(plan: plan, new_content: long_content,
      base_revision: plan.current_revision, actor_type: "human", actor_id: author.id)
    thread = create(:comment_thread, plan: plan, created_by_user: author,
      anchor_text: "Main paragraph 40 with a stable reading position.")
    thread.comments.create!(author_type: "human", author_id: author.id, body_markdown: "Keep this anchored")
    visit plan_page_path(plan)
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all, wait: 10)
    expect(page).to have_css("#plan-content-body mark[data-thread-id='comment_thread_#{thread.id}']", text: "Main paragraph 40", wait: 10)
    page.execute_script("document.querySelectorAll('#plan-content-body p')[40].scrollIntoView({block: 'start'})")
    before = page.evaluate_script("document.querySelectorAll('#plan-content-body p')[40].getBoundingClientRect().top")

    Coplan::Plans::ReplaceContent.call(plan: plan.reload,
      new_content: long_content.sub("Opening words.", "Opening words. A remote addition above the reader."),
      base_revision: plan.current_revision, actor_type: "local_agent", actor_id: author.id)

    expect(page).to have_css("#plan-content-body", text: "A remote addition above the reader.", wait: 10)
    Selenium::WebDriver::Wait.new(timeout: 5).until do
      after = page.evaluate_script("Array.from(document.querySelectorAll('#plan-content-body p')).find(p => p.textContent.startsWith('Main paragraph 40'))?.getBoundingClientRect().top")
      after && (after - before).abs <= 24
    end
    expect(page).to have_css(".content-nav__item--remote-change[data-heading-id='introduction']")
    expect(page).to have_css("#plan-content-body mark[data-thread-id='comment_thread_#{thread.id}']", text: "Main paragraph 40", wait: 10)
  end
end
