require "rails_helper"

RSpec.describe Coplan::Urls::Resolve do
  describe ".direct_plan_ids" do
    let(:author) { create(:coplan_user, username: "hampton") }
    let(:library) { author.library }
    let(:folder) { create(:folder, name: "LiveOrder", created_by_user: author) }
    let(:nested) { create(:folder, name: "Archive", parent: folder, created_by_user: author) }

    def placed_plan(title, in_folder)
      create(:plan, :published, created_by_user: author, title: title).tap do |plan|
        Coplan::Plans::Place.call(plan: plan, folder: in_folder, actor: author) if in_folder
      end.reload
    end

    def slug_path(plan)
      plan.url_path.delete_prefix("#{library.handle}/")
    end

    def queries
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
      count
    end

    it "answers what .call answers for plans filed, nested, unfiled and suffixed" do
      filed = placed_plan("Cart Roadmap", folder)
      deep = placed_plan("Old Plan", nested)
      unfiled = placed_plan("Loose Notes", nil)
      first = placed_plan("Same Title", folder)
      twin = placed_plan("Same Title", folder)
      expect(twin.slug_suffix).to be_present

      plans = [ filed, deep, unfiled, first, twin ]
      addresses = plans.map { |plan| [ library, slug_path(plan) ] }
      expect(described_class.direct_plan_ids(addresses)).to eq(addresses.zip(plans.map(&:id)).to_h)
      plans.each do |plan|
        expect(described_class.call(handle: library.handle, slug_path: slug_path(plan)).plan).to eq(plan)
      end
    end

    it "normalizes segments the way .call does" do
      plan = placed_plan("Cart Roadmap", folder)
      address = [ library, "/LiveOrder//Cart-Roadmap/" ]

      expect(described_class.direct_plan_ids([ address ])).to eq(address => plan.id)
    end

    it "leaves out folders, which win over a plan with the same slug" do
      placed_plan("LiveOrder", nil)
      folder

      expect(described_class.call(handle: library.handle, slug_path: "liveorder").plan).to be_nil
      expect(described_class.direct_plan_ids([ [ library, "liveorder" ], [ library, "liveorder/archive" ] ])).to eq({})
    end

    it "leaves out stale paths for .call to follow through aliases" do
      plan = placed_plan("Cart Roadmap", folder)
      retitle_plan(plan, "Basket Roadmap")

      expect(described_class.direct_plan_ids([ [ library, "liveorder/cart-roadmap" ] ])).to eq({})
      expect(described_class.call(handle: library.handle, slug_path: "liveorder/cart-roadmap").redirect_to_path)
        .to eq("hampton/liveorder/basket-roadmap")
    end

    it "does not find a plan filed elsewhere or under a missing folder" do
      placed_plan("Cart Roadmap", nested)

      expect(described_class.direct_plan_ids([ [ library, "liveorder/cart-roadmap" ], [ library, "nope/cart-roadmap" ], [ library, "cart-roadmap" ] ]))
        .to eq({})
    end

    it "costs one query per folder depth plus one for plans, however many addresses" do
      plans = Array.new(12) { |index| placed_plan("Plan #{index}", index.even? ? folder : nested) }
      addresses = plans.map { |plan| [ library, slug_path(plan) ] }
      result = nil

      one = queries { described_class.direct_plan_ids(addresses.last(1)) }
      many = queries { result = described_class.direct_plan_ids(addresses) }

      expect(result).to eq(addresses.zip(plans.map(&:id)).to_h)
      # liveorder, then archive or a plan slug, then a plan slug in archive.
      expect(many).to eq(4)
      expect(one).to eq(many)
    end
  end
end
