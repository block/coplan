require "rails_helper"

RSpec.describe "Document delivery ordering", type: :system do
  it "keeps the newest body, header, and table anchors when an older render finishes last" do
    author = create(:coplan_user, email: "delivery-order@example.com")
    source = "# Delivery order\n\n| Name |\n|---|\n| Keep |\n"
    plan = Coplan::Plans::Create.call(content: source, user: author)
    thread = create(:comment_thread, plan: plan, anchor_text: "Keep", anchor_kind: "table_cell",
      anchor_revision: 1, anchor_start: source.index("Keep"), anchor_end: source.index("Keep") + 4)
    create(:comment, comment_thread: thread, author_id: author.id)
    visit sign_in_path
    fill_in "Email address", with: author.email
    click_button "Sign In"
    expect(page).to have_current_path(library_page_path(author))
    visit plan_page_path(plan)
    expect(page).to have_css("#plan-content-body[data-coplan--live-update-revision-value='1']")

    payloads = []
    allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |*, content:| payloads << content.to_s }
    deliveries = [ 2, 3 ].to_h do |revision|
      content = source + "\nRevision #{revision}.\n"
      version = create(:plan_version, plan: plan, revision: revision, content_markdown: content)
      plan.update!(current_plan_version: version, current_revision: revision)
      plan.update_columns(updated_at: Time.current - revision.hours) # Clock skew must not veto a later revision.
      thread.update_column(:anchor_revision, revision)
      payloads.clear
      Coplan::Broadcaster.replace_plan_after_commit(plan)
      [ revision, payloads.join ]
    end

    page.execute_script("Turbo.renderStreamMessage(arguments[0])", deliveries.fetch(3))
    expect(page).to have_css("#plan-content-body[data-coplan--live-update-revision-value='3']")
    expect(page).to have_css("#plan-header[data-plan-revision='3']")
    header = find("#plan-header").text
    digest = Digest::SHA256.hexdigest(plan.current_content)
    selector = "#plan-threads [data-thread-id='#{thread.id}']"
    expect(page).to have_css("#{selector}[data-anchor-digest='#{digest}']", visible: :all)

    # Wait for Turbo to finish applying the deliberately late stream, even
    # when its incorrect replacement would leave the body unchanged.
    page.evaluate_async_script(<<~JS, deliveries.fetch(2))
      const markup = arguments[0], done = arguments[1];
      Turbo.renderStreamMessage(markup);
      requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(done, 0)));
    JS
    expect(find("#plan-header").text).to eq(header)
    expect(page).to have_css("#{selector}[data-anchor-digest='#{digest}']", visible: :all)
    expect(page).to have_css("#plan-content-body[data-coplan--live-update-revision-value='3']", text: "Revision 3.")
  end

  it "keeps newer visibility metadata when a same-revision content header arrives late" do
    author = create(:coplan_user, email: "metadata-order@example.com")
    plan = Coplan::Plans::Create.call(content: "# Visibility order\n\nContent.", user: author)
    plan.update!(visibility: "draft")
    visit sign_in_path
    fill_in "Email address", with: author.email
    click_button "Sign In"
    expect(page).to have_current_path(library_page_path(author))
    visit plan_page_path(plan)
    expect(page).to have_css("#plan-header .plan-visibility-button[data-visibility='draft']")

    payloads = []
    allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |*, content:| payloads << content.to_s }
    Coplan::Broadcaster.replace_plan_after_commit(plan)
    stale = payloads.join
    plan.update!(visibility: "published")
    payloads.clear
    Coplan::Broadcaster.replace_to(plan, target: "plan-header", partial: "coplan/plans/header", locals: { plan: plan })
    page.execute_script("Turbo.renderStreamMessage(arguments[0])", payloads.join)
    expect(page).to have_css("#plan-header .plan-visibility-button[data-visibility='published']")
    page.evaluate_async_script(<<~JS, stale)
      const done = arguments[1];
      Turbo.renderStreamMessage(arguments[0]);
      requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(done, 0)));
    JS
    expect(page).to have_css("#plan-header .plan-visibility-button[data-visibility='published']")
  end
end
