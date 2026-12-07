require "rails_helper"

RSpec.describe Coplan::User, type: :model do
  it "is valid with valid attributes" do
    user = create(:coplan_user)
    expect(user).to be_valid
  end

  it "does not create a library when a People record is provisioned" do
    user = create(:coplan_user, username: "newperson")

    expect(Coplan::Library.where(owner: user)).not_to exist
    expect(user.library.handle).to eq("newperson")
    expect(Coplan::Library.where(owner: user).count).to eq(1)
  end

  it "requires external_id" do
    user = build(:coplan_user, external_id: nil)
    expect(user).not_to be_valid
    expect(user.errors[:external_id]).to include("can't be blank")
  end

  it "requires name" do
    user = build(:coplan_user, name: nil)
    expect(user).not_to be_valid
    expect(user.errors[:name]).to include("can't be blank")
  end

  it "defaults notification_preferences to empty hash" do
    user = Coplan::User.new
    expect(user.notification_preferences).to eq({})
  end

  it "defaults metadata to empty hash" do
    user = Coplan::User.new
    expect(user.metadata).to eq({})
  end

  it "persists profile fields" do
    user = create(:coplan_user,
      avatar_url: "https://example.com/avatar.png",
      title: "Staff Engineer",
      team: "Platform"
    )
    user.reload
    expect(user.avatar_url).to eq("https://example.com/avatar.png")
    expect(user.title).to eq("Staff Engineer")
    expect(user.team).to eq("Platform")
  end

  describe "engine-owned settings" do
    it "defaults new users to System and Ctrl+Space" do
      user = described_class.new
      expect(user.theme_preference).to eq("system")
      expect(user.voice_hotkey).to eq("ctrl_space")
    end

    it "preserves settings when a host replaces metadata" do
      user = create(:coplan_user, theme_preference: "dark", voice_hotkey: "off",
        notification_preferences: { "slack" => true })

      user.update!(metadata: { "department" => "Engineering" })
      user.reload

      expect(user.theme_preference).to eq("dark")
      expect(user.voice_hotkey).to eq("off")
      expect(user.notification_preferences).to eq("slack" => true)
    end

    it "ignores stale preferences supplied through host metadata" do
      user = create(:coplan_user, theme_preference: "light", voice_hotkey: "alt")
      user.update!(metadata: { "theme_preference" => "system", "voice_hotkey" => "shift" })
      expect(user.reload.theme_preference).to eq("light")
      expect(user.voice_hotkey).to eq("alt")
    end

    it "defaults the app theme to the site default and accepts every theme" do
      expect(described_class.new.app_theme).to eq("default")
      expect(described_class::APP_THEMES).to eq([ "default", *Coplan::Themes.keys ])
      Coplan::Themes.keys.each do |key|
        expect(build(:coplan_user, app_theme: key)).to be_valid
      end
    end

    it "rejects an unknown app theme" do
      user = build(:coplan_user, app_theme: "hotdog-stand")
      expect(user).not_to be_valid
      expect(user.errors[:app_theme]).to be_present
    end

    it "still saves a user whose stored theme Coplan no longer ships" do
      user = create(:coplan_user)
      user.update_column(:app_theme, "retired")
      expect(user.reload.update(name: "Renamed")).to be(true)
    end

    it "validates allowed settings" do
      user = build(:coplan_user, theme_preference: "invalid", voice_hotkey: "F13", document_width: "enormous")
      expect(user).not_to be_valid
      expect(user.errors[:theme_preference]).to be_present
      expect(user.errors[:voice_hotkey]).to be_present
      expect(user.errors[:document_width]).to be_present
    end

    it "defaults the document width to Standard and accepts every width" do
      expect(described_class.new.document_width).to eq("standard")
      described_class::DOCUMENT_WIDTHS.each do |width|
        expect(build(:coplan_user, document_width: width)).to be_valid
      end
    end
  end

  describe "username" do
    it "persists an explicitly set username" do
      user = create(:coplan_user, username: "alice")
      user.reload
      expect(user.username).to eq("alice")
    end

    it "allows nil username" do
      user = create(:coplan_user, username: nil)
      expect(user).to be_valid
      expect(user.username).to be_nil
    end

    it "validates format" do
      user = build(:coplan_user, username: "Has Spaces")
      expect(user).not_to be_valid
      expect(user.errors[:username]).to be_present
    end

    it "validates uniqueness" do
      create(:coplan_user, username: "taken")
      user2 = build(:coplan_user, username: "taken")
      expect(user2).not_to be_valid
      expect(user2.errors[:username]).to include("has already been taken")
    end
  end

  it "persists notification_preferences" do
    user = create(:coplan_user, notification_preferences: { "slack" => true })
    user.reload
    expect(user.notification_preferences).to eq("slack" => true)
  end
end
