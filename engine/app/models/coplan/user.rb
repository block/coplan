module Coplan
  class User < ApplicationRecord
    # Light/dark mode, not an app theme (docs/THEMES.md). The "theme" names
    # predate app themes and are persisted, so they stay.
    THEME_PREFERENCES = %w[system light dark].freeze

    # The app theme picked in Settings (docs/THEMES.md). "default" follows
    # the host's config.default_theme, so a host can change it for everyone
    # who hasn't chosen.
    DEFAULT_APP_THEME = "default".freeze
    APP_THEMES = ([ DEFAULT_APP_THEME ] + Themes.keys).freeze

    # Which key holds the microphone open for push-to-talk commenting.
    # A short list rather than a free capture: each one carries its own
    # feel in the browser (a bare modifier needs a hold delay, because
    # people press it while typing; a chord doesn't), and the tooltip on
    # the mic has to be able to name it.
    VOICE_HOTKEYS = %w[ctrl_space shift alt off].freeze
    DEFAULT_VOICE_HOTKEY = "ctrl_space".freeze

    # Names for the keys, for the settings row and the mic's own tooltip.
    # Alt is written out both ways because the server can't know which
    # keyboard is in front of the person; the voice controller narrows it
    # to ⌥ Option on a Mac once it's running.
    VOICE_HOTKEY_LABELS = {
      "ctrl_space" => "Ctrl+Space",
      "shift" => "Shift",
      "alt" => "Option / Alt",
      "off" => "Off"
    }.freeze

    # How wide plan pages and the editor are. Standard keeps the shared page
    # width, Wide allows a longer line, and Full uses the whole window. The
    # Dual editor always uses the whole window, since it holds two panes.
    DOCUMENT_WIDTHS = %w[standard wide full].freeze
    DEFAULT_DOCUMENT_WIDTH = "standard".freeze

    has_many :api_tokens, dependent: :destroy
    has_many :agent_connection_requests, dependent: :delete_all
    has_many :created_plans, class_name: "Coplan::Plan", foreign_key: :created_by_user_id, dependent: :nullify, inverse_of: :created_by_user
    has_many :created_folders, class_name: "Coplan::Folder", foreign_key: :created_by_user_id, dependent: :nullify, inverse_of: :created_by_user
    has_many :plan_collaborators, dependent: :destroy
    has_many :notifications, dependent: :destroy
    has_many :comment_reactions, class_name: "Coplan::CommentReaction", dependent: :delete_all
    has_many :review_requests, foreign_key: :reviewer_id, dependent: :destroy
    has_many :web_push_subscriptions, class_name: "Coplan::WebPushSubscription", dependent: :destroy

    validates :external_id, presence: true, uniqueness: true
    # Settings belong to the engine; metadata is replaceable host/directory data.
    validates :theme_preference, inclusion: { in: THEME_PREFERENCES }
    # Only a new choice is checked: a later Coplan release can remove a
    # theme, and the sign-in sync must still save users who picked it. Their
    # pages fall back to the default (Themes.resolve).
    validates :app_theme, inclusion: { in: APP_THEMES }, if: :app_theme_changed?
    validates :voice_hotkey, inclusion: { in: VOICE_HOTKEYS }
    validates :document_width, inclusion: { in: DOCUMENT_WIDTHS }
    validates :name, presence: true
    validates :email, uniqueness: true, allow_nil: true
    validates :username, uniqueness: true, allow_nil: true,
      format: { with: /\A[a-z0-9][a-z0-9._-]*\z/, message: "must be lowercase alphanumeric (dots, hyphens, underscores allowed)" }

    after_initialize { self.metadata ||= {} }
    after_initialize { self.notification_preferences ||= {} }

    # People sync creates user records for colleagues who have never used
    # Coplan. Keep those records passive until the app needs a library,
    # whether on sign-in, a profile visit, or rendering an author link.
    def library
      @library ||= Library.for(self)
    end

    def self.ransackable_attributes(auth_object = nil)
      %w[id external_id name username email admin avatar_url title team created_at updated_at]
    end

    def self.ransackable_associations(auth_object = nil)
      %w[api_tokens plan_collaborators]
    end
  end
end
