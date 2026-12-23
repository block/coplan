# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_23_204100) do
  create_table "active_admin_comments", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "author_id"
    t.string "author_type"
    t.text "body"
    t.datetime "created_at", null: false
    t.string "namespace"
    t.bigint "resource_id"
    t.string "resource_type"
    t.datetime "updated_at", null: false
    t.index [ "author_type", "author_id" ], name: "index_active_admin_comments_on_author"
    t.index [ "namespace" ], name: "index_active_admin_comments_on_namespace"
    t.index [ "resource_type", "resource_id" ], name: "index_active_admin_comments_on_resource"
  end

  create_table "active_storage_attachments", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", comment: "Created by Coplan engine", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.string "record_id", limit: 36, null: false
    t.string "record_type", null: false
    t.index [ "blob_id" ], name: "index_active_storage_attachments_on_blob_id"
    t.index [ "record_type", "record_id", "name", "blob_id" ], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", comment: "Created by Coplan engine", force: :cascade do |t|
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.string "content_type"
    t.datetime "created_at", null: false
    t.string "filename", null: false
    t.string "key", null: false
    t.text "metadata"
    t.string "service_name", null: false
    t.index [ "key" ], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", comment: "Created by Coplan engine", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index [ "blob_id", "variation_digest" ], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "coplan_agent_connection_requests", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "device_code_digest", null: false
    t.datetime "expires_at", null: false
    t.datetime "last_polled_at"
    t.string "name", limit: 100, null: false
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.string "user_code_digest", null: false
    t.string "user_id", limit: 36
    t.index [ "device_code_digest" ], name: "index_coplan_agent_connection_requests_on_device_code_digest", unique: true
    t.index [ "expires_at" ], name: "index_coplan_agent_connection_requests_on_expires_at"
    t.index [ "user_code_digest" ], name: "index_coplan_agent_connection_requests_on_user_code_digest", unique: true
    t.index [ "user_id" ], name: "index_coplan_agent_connection_requests_on_user_id"
  end

  create_table "coplan_agent_events", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "acked_at"
    t.string "api_token_id", limit: 36, null: false
    t.string "comment_id", limit: 36
    t.string "comment_thread_id", limit: 36
    t.datetime "created_at", null: false
    t.string "event_type", null: false
    t.json "payload"
    t.string "plan_id", limit: 36, null: false
    t.index [ "api_token_id", "acked_at" ], name: "index_coplan_agent_events_on_api_token_id_and_acked_at"
    t.index [ "api_token_id", "id" ], name: "index_coplan_agent_events_on_api_token_id_and_id"
    t.index [ "comment_id" ], name: "index_coplan_agent_events_on_comment_id"
    t.index [ "plan_id" ], name: "index_coplan_agent_events_on_plan_id"
  end

  create_table "coplan_agent_harnesses", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "display_name", null: false
    t.string "icon_url"
    t.string "key", null: false
    t.datetime "updated_at", null: false
    t.index [ "key" ], name: "index_coplan_agent_harnesses_on_key", unique: true
  end

  create_table "coplan_agent_sessions", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "agent_name", null: false
    t.string "api_token_id", limit: 36, null: false
    t.datetime "created_at", null: false
    t.datetime "last_activity_at"
    t.datetime "last_transport_at"
    t.string "plan_id", limit: 36, null: false
    t.string "state", default: "pending", null: false
    t.string "state_detail"
    t.datetime "updated_at", null: false
    t.integer "wake_failures_count", default: 0, null: false
    t.string "wake_secret"
    t.string "wake_url"
    t.integer "wakes_answered_count", default: 0, null: false
    t.index [ "api_token_id" ], name: "index_coplan_agent_sessions_on_api_token_id"
    t.index [ "plan_id", "api_token_id" ], name: "index_coplan_agent_sessions_on_plan_id_and_api_token_id", unique: true
  end

  create_table "coplan_api_tokens", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "agent_name"
    t.datetime "created_at", null: false
    t.timestamp "expires_at"
    t.timestamp "last_used_at"
    t.json "metadata"
    t.string "name", null: false
    t.string "parent_id", limit: 36
    t.timestamp "revoked_at"
    t.string "token_digest", null: false
    t.string "token_prefix", limit: 8
    t.datetime "updated_at", null: false
    t.string "user_id", limit: 36, null: false
    t.index [ "parent_id", "revoked_at" ], name: "index_coplan_api_tokens_on_parent_id_and_revoked_at"
    t.index [ "token_digest" ], name: "index_coplan_api_tokens_on_token_digest", unique: true
    t.index [ "user_id" ], name: "index_coplan_api_tokens_on_user_id"
  end

  create_table "coplan_comment_reactions", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "comment_id", limit: 36, null: false
    t.datetime "created_at", null: false
    t.string "kind", null: false
    t.datetime "updated_at", null: false
    t.string "user_id", limit: 36, null: false
    t.index [ "comment_id", "user_id", "kind" ], name: "index_coplan_comment_reactions_on_comment_user_kind", unique: true
    t.index [ "user_id" ], name: "index_coplan_comment_reactions_on_user_id"
  end

  create_table "coplan_comment_threads", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "addressed_in_plan_version_id", limit: 36
    t.text "anchor_context"
    t.integer "anchor_end"
    t.string "anchor_kind"
    t.integer "anchor_revision"
    t.integer "anchor_start"
    t.text "anchor_text"
    t.datetime "created_at", null: false
    t.string "created_by_user_id", limit: 36, null: false
    t.integer "end_line"
    t.boolean "out_of_date", default: false, null: false
    t.string "out_of_date_since_version_id", limit: 36
    t.string "plan_id", limit: 36, null: false
    t.string "plan_version_id", limit: 36, null: false
    t.string "resolved_by_user_id", limit: 36
    t.integer "start_line"
    t.string "status", default: "open", null: false
    t.datetime "updated_at", null: false
    t.index [ "addressed_in_plan_version_id" ], name: "fk_rails_e7003e0df7"
    t.index [ "created_by_user_id" ], name: "fk_rails_88fb5e06ca"
    t.index [ "out_of_date_since_version_id" ], name: "fk_rails_be37c1499d"
    t.index [ "plan_id", "out_of_date" ], name: "index_coplan_comment_threads_on_plan_id_and_out_of_date"
    t.index [ "plan_id", "status" ], name: "index_coplan_comment_threads_on_plan_id_and_status"
    t.index [ "plan_version_id" ], name: "fk_rails_676660f283"
    t.index [ "resolved_by_user_id" ], name: "fk_rails_8625e1eb43"
  end

  create_table "coplan_comments", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "agent_harness_id", limit: 36
    t.string "agent_name"
    t.string "api_token_id", limit: 36
    t.string "author_id", limit: 36
    t.string "author_type", null: false
    t.text "body_markdown", null: false
    t.string "comment_thread_id", limit: 36, null: false
    t.json "component_selection"
    t.datetime "created_at", null: false
    t.datetime "deleted_at"
    t.integer "reactions_version", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index [ "agent_harness_id" ], name: "index_coplan_comments_on_agent_harness_id"
    t.index [ "api_token_id" ], name: "index_coplan_comments_on_api_token_id"
    t.index [ "comment_thread_id", "created_at" ], name: "index_coplan_comments_on_comment_thread_id_and_created_at"
    t.index [ "created_at" ], name: "index_coplan_comments_on_created_at"
  end

  create_table "coplan_component_bundles", id: { type: :string, limit: 64 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.text "source", size: :long, null: false
  end

  create_table "coplan_daily_activities", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.date "day", null: false
    t.bigint "page_views", default: 0, null: false
    t.string "visitor_key", limit: 64, null: false
    t.index [ "day", "visitor_key" ], name: "index_coplan_daily_activities_on_day_and_visitor_key", unique: true
  end

  create_table "coplan_edit_leases", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.timestamp "expires_at", null: false
    t.string "holder_id", limit: 36
    t.string "holder_type", null: false
    t.timestamp "last_heartbeat_at", null: false
    t.string "lease_token_digest", null: false
    t.string "plan_id", limit: 36, null: false
    t.datetime "updated_at", null: false
    t.index [ "plan_id" ], name: "index_coplan_edit_leases_on_plan_id", unique: true
  end

  create_table "coplan_edit_sessions", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "actor_id", limit: 36
    t.string "actor_type", null: false
    t.integer "base_revision", null: false
    t.text "change_summary"
    t.timestamp "committed_at"
    t.datetime "created_at", null: false
    t.text "draft_content", size: :long
    t.timestamp "expires_at", null: false
    t.json "operations_json", null: false
    t.string "plan_id", limit: 36, null: false
    t.string "plan_version_id", limit: 36
    t.string "status", default: "open", null: false
    t.datetime "updated_at", null: false
    t.index [ "plan_id", "status" ], name: "index_coplan_edit_sessions_on_plan_id_and_status"
    t.index [ "plan_version_id" ], name: "fk_rails_14c3f0737b"
  end

  create_table "coplan_embed_domains", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "hostname", null: false
    t.datetime "updated_at", null: false
    t.index [ "hostname" ], name: "index_coplan_embed_domains_on_hostname", unique: true
  end

  create_table "coplan_folders", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "created_by_user_id", limit: 36
    t.string "description"
    t.string "library_id", limit: 36, null: false
    t.string "name", null: false
    t.string "parent_id", limit: 36
    t.string "slug", null: false
    t.datetime "updated_at", null: false
    t.index [ "created_by_user_id" ], name: "index_coplan_folders_on_created_by_user_id"
    t.index [ "library_id", "parent_id", "name" ], name: "index_coplan_folders_on_library_id_and_parent_id_and_name", unique: true
    t.index [ "library_id", "parent_id", "slug" ], name: "index_coplan_folders_on_library_and_parent_and_slug", unique: true
    t.index [ "library_id" ], name: "index_coplan_folders_on_library_id"
    t.index [ "parent_id" ], name: "index_coplan_folders_on_parent_id"
  end

  create_table "coplan_libraries", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "handle", null: false
    t.string "name", default: "Library", null: false
    t.string "owner_id", limit: 36, null: false
    t.string "owner_type", null: false
    t.datetime "updated_at", null: false
    t.index [ "handle" ], name: "index_coplan_libraries_on_handle", unique: true
    t.index [ "owner_type", "owner_id" ], name: "index_coplan_libraries_on_owner_type_and_owner_id", unique: true
  end

  create_table "coplan_library_events", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "actor_id", limit: 36
    t.string "actor_type", null: false
    t.text "after_value"
    t.string "agent_name"
    t.string "api_token_id", limit: 36
    t.text "before_value"
    t.datetime "created_at", null: false
    t.string "event_type", null: false
    t.string "folder_id", limit: 36
    t.string "library_id", limit: 36, null: false
    t.json "metadata"
    t.string "plan_id", limit: 36
    t.string "run_id", limit: 36
    t.index [ "api_token_id" ], name: "index_coplan_library_events_on_api_token_id"
    t.index [ "event_type" ], name: "index_coplan_library_events_on_event_type"
    t.index [ "library_id", "created_at" ], name: "index_coplan_library_events_on_library_id_and_created_at"
    t.index [ "plan_id" ], name: "index_coplan_library_events_on_plan_id"
    t.index [ "run_id" ], name: "index_coplan_library_events_on_run_id"
  end

  create_table "coplan_notification_deliveries", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "channel", null: false
    t.datetime "created_at", null: false
    t.string "error_code"
    t.string "external_id"
    t.string "notification_id", limit: 36, null: false
    t.datetime "sent_at"
    t.string "status", null: false
    t.datetime "updated_at", null: false
    t.index [ "channel", "status", "created_at" ], name: "index_coplan_notification_deliveries_on_channel_and_status"
    t.index [ "notification_id", "channel" ], name: "index_coplan_delivery_on_notification_and_channel", unique: true
  end

  create_table "coplan_notifications", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "comment_id", limit: 36
    t.string "comment_thread_id", limit: 36
    t.datetime "created_at", null: false
    t.string "plan_id", limit: 36, null: false
    t.timestamp "read_at"
    t.string "reason", null: false
    t.string "review_request_id", limit: 36
    t.datetime "updated_at", null: false
    t.string "user_id", limit: 36, null: false
    t.index [ "comment_id" ], name: "fk_rails_c70f93334a"
    t.index [ "comment_thread_id", "user_id" ], name: "index_coplan_notifications_on_thread_and_user"
    t.index [ "plan_id" ], name: "index_coplan_notifications_on_plan_id"
    t.index [ "review_request_id" ], name: "index_coplan_notifications_on_review_request_id"
    t.index [ "user_id", "read_at" ], name: "index_coplan_notifications_on_user_id_and_read_at"
  end

  create_table "coplan_plan_collaborators", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "added_by_user_id", limit: 36
    t.datetime "approved_at"
    t.datetime "created_at", null: false
    t.text "highlighted_reason"
    t.string "plan_id", limit: 36, null: false
    t.string "role", null: false
    t.datetime "updated_at", null: false
    t.string "user_id", limit: 36, null: false
    t.index [ "added_by_user_id" ], name: "index_coplan_plan_collaborators_on_added_by_user_id"
    t.index [ "plan_id", "user_id" ], name: "index_coplan_plan_collaborators_on_plan_id_and_user_id", unique: true
    t.index [ "plan_id" ], name: "index_coplan_plan_collaborators_on_plan_id"
    t.index [ "user_id" ], name: "index_coplan_plan_collaborators_on_user_id"
  end

  create_table "coplan_plan_events", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "actor_id", limit: 36
    t.string "actor_type", null: false
    t.text "after_value"
    t.string "agent_name"
    t.string "api_token_id", limit: 36
    t.text "before_value"
    t.datetime "created_at", null: false
    t.string "event_type", null: false
    t.string "field"
    t.json "metadata"
    t.string "plan_id", limit: 36, null: false
    t.index [ "api_token_id" ], name: "index_coplan_plan_events_on_api_token_id"
    t.index [ "event_type" ], name: "index_coplan_plan_events_on_event_type"
    t.index [ "plan_id", "created_at" ], name: "index_coplan_plan_events_on_plan_id_and_created_at"
    t.index [ "plan_id" ], name: "index_coplan_plan_events_on_plan_id"
  end

  create_table "coplan_plan_favorites", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "last_viewed_at", null: false
    t.integer "last_viewed_revision"
    t.string "plan_id", limit: 36, null: false
    t.datetime "updated_at", null: false
    t.string "user_id", limit: 36, null: false
    t.index [ "plan_id" ], name: "index_coplan_plan_favorites_on_plan_id"
    t.index [ "user_id", "last_viewed_at" ], name: "index_coplan_plan_favorites_on_user_id_and_last_viewed_at"
    t.index [ "user_id", "plan_id" ], name: "index_coplan_plan_favorites_on_user_id_and_plan_id", unique: true
  end

  create_table "coplan_plan_placements", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "folder_id", limit: 36, null: false
    t.string "library_id", limit: 36, null: false
    t.string "placed_by_user_id", limit: 36
    t.string "plan_id", limit: 36, null: false
    t.datetime "updated_at", null: false
    t.index [ "folder_id" ], name: "index_coplan_plan_placements_on_folder_id"
    t.index [ "library_id", "folder_id", "plan_id" ], name: "index_coplan_placements_covering_folder_counts"
    t.index [ "library_id" ], name: "index_coplan_plan_placements_on_library_id"
    t.index [ "placed_by_user_id" ], name: "fk_rails_ef17324b42"
    t.index [ "plan_id" ], name: "index_coplan_plan_placements_on_plan_id", unique: true
  end

  create_table "coplan_plan_reads", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "last_seen_at", null: false
    t.integer "last_seen_revision", default: 0, null: false
    t.string "plan_id", limit: 36, null: false
    t.string "reader_id", limit: 36, null: false
    t.string "reader_type", null: false
    t.datetime "updated_at", null: false
    t.index [ "plan_id", "reader_type", "reader_id" ], name: "index_coplan_plan_reads_on_plan_and_reader", unique: true
  end

  create_table "coplan_plan_tags", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "plan_id", limit: 36, null: false
    t.string "tag_id", limit: 36, null: false
    t.datetime "updated_at", null: false
    t.index [ "plan_id", "tag_id" ], name: "index_coplan_plan_tags_on_plan_id_and_tag_id", unique: true
    t.index [ "tag_id" ], name: "index_coplan_plan_tags_on_tag_id"
  end

  create_table "coplan_plan_types", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.json "default_tags"
    t.text "description"
    t.string "icon", limit: 50
    t.json "metadata"
    t.string "name", null: false
    t.text "template_content"
    t.datetime "updated_at", null: false
    t.index [ "name" ], name: "index_coplan_plan_types_on_name", unique: true
  end

  create_table "coplan_plan_versions", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "actor_id", limit: 36
    t.string "actor_type", null: false
    t.string "agent_name"
    t.string "ai_model"
    t.string "ai_provider"
    t.virtual "analytics_actor_type", type: :string, limit: 16, as: "left(`actor_type`,16)"
    t.virtual "analytics_named_agent", type: :boolean, as: "regexp_like(`agent_name`,_utf8mb4'[^[:space:]]')"
    t.string "api_token_id", limit: 36
    t.integer "base_revision"
    t.text "change_summary"
    t.text "content_markdown", size: :medium, null: false
    t.string "content_sha256", null: false
    t.timestamp "created_at", null: false
    t.text "diff_unified", size: :medium
    t.integer "lines_added"
    t.integer "lines_removed"
    t.json "operations_json"
    t.string "plan_id", limit: 36, null: false
    t.text "prompt_excerpt"
    t.text "reason"
    t.integer "revision", null: false
    t.virtual "source_agent_name", type: :string, collation: "utf8mb4_bin", as: "left(if(regexp_like(nullif(json_unquote(json_extract(`writing_provenance`,_utf8mb4'$.write_source.agent_name')),_utf8mb4'null'),_utf8mb4'[^[:space:]]'),nullif(json_unquote(json_extract(`writing_provenance`,_utf8mb4'$.write_source.agent_name')),_utf8mb4'null'),`agent_name`),255)"
    t.virtual "source_harness", type: :string, collation: "utf8mb4_bin", as: "left(nullif(json_unquote(json_extract(`writing_provenance`,_utf8mb4'$.write_source.harness')),_utf8mb4'null'),255)"
    t.virtual "source_kind", type: :string, limit: 16, collation: "utf8mb4_bin", as: "left(nullif(json_unquote(json_extract(`writing_provenance`,_utf8mb4'$.write_source.kind')),_utf8mb4'null'),16)"
    t.json "writing_provenance"
    t.json "component_catalog"
    t.index [ "api_token_id" ], name: "index_coplan_plan_versions_on_api_token_id"
    t.index [ "created_at", "revision", "analytics_actor_type", "analytics_named_agent", "api_token_id", "source_kind", "source_harness", "source_agent_name" ], name: "index_coplan_plan_versions_on_analytics_edits"
    t.index [ "created_at" ], name: "index_coplan_plan_versions_on_created_at"
    t.index [ "plan_id", "created_at" ], name: "index_coplan_plan_versions_on_plan_id_and_created_at"
    t.index [ "plan_id", "revision" ], name: "index_coplan_plan_versions_on_plan_id_and_revision", unique: true
    t.index [ "plan_id" ], name: "index_coplan_plan_versions_on_plan_id"
  end

  create_table "coplan_plan_viewers", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "last_seen_at", null: false
    t.string "plan_id", limit: 36, null: false
    t.datetime "updated_at", null: false
    t.string "user_id", limit: 36, null: false
    t.index [ "last_seen_at" ], name: "index_coplan_plan_viewers_on_last_seen_at"
    t.index [ "plan_id", "user_id" ], name: "index_coplan_plan_viewers_on_plan_id_and_user_id", unique: true
    t.index [ "user_id" ], name: "fk_rails_6e3ee700a1"
  end

  create_table "coplan_plans", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "archived_at"
    t.datetime "created_at", null: false
    t.string "created_by_user_id", limit: 36, null: false
    t.string "creation_key", limit: 36
    t.string "current_plan_version_id", limit: 36
    t.integer "current_revision", default: 0, null: false
    t.json "metadata"
    t.string "plan_type_id", limit: 36, null: false
    t.boolean "reset_reviews_on_change", default: true, null: false
    t.string "review_policy_write_id", limit: 36
    t.bigint "review_policy_write_sequence"
    t.bigint "review_sequence", default: 0, null: false
    t.text "search_text", size: :medium
    t.string "slug", null: false
    t.string "slug_suffix", limit: 8
    t.text "summary"
    t.string "summary_content_sha256", limit: 64
    t.datetime "summary_generated_at"
    t.text "title", null: false
    t.datetime "updated_at", null: false
    t.string "visibility", default: "published", null: false
    t.json "writing_provenance_backfill"
    t.json "writing_provenance_summary"
    t.index [ "archived_at" ], name: "index_coplan_plans_on_archived_at"
    t.index [ "created_at" ], name: "index_coplan_plans_on_created_at"
    t.index [ "created_by_user_id", "creation_key" ], name: "index_coplan_plans_on_author_and_creation_key", unique: true
    t.index [ "created_by_user_id", "updated_at" ], name: "index_coplan_plans_on_author_and_updated_at"
    t.index [ "created_by_user_id" ], name: "index_coplan_plans_on_created_by_user_id"
    t.index [ "current_plan_version_id" ], name: "fk_rails_c401577583"
    t.index [ "plan_type_id" ], name: "index_coplan_plans_on_plan_type_id"
    t.index [ "search_text" ], name: "index_coplan_plans_on_search_text", type: :fulltext
    t.index [ "slug", "slug_suffix" ], name: "index_coplan_plans_on_slug_and_suffix"
    t.index [ "updated_at" ], name: "index_coplan_plans_on_updated_at"
    t.index [ "visibility", "updated_at" ], name: "index_coplan_plans_on_visibility_and_updated_at"
    t.index [ "visibility" ], name: "index_coplan_plans_on_visibility"
  end

  create_table "coplan_references", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "key"
    t.string "plan_id", limit: 36, null: false
    t.string "reference_type", null: false
    t.string "source", null: false
    t.string "target_plan_id", limit: 36
    t.string "title"
    t.datetime "updated_at", null: false
    t.text "url", null: false, collation: "utf8mb4_bin"
    t.virtual "url_digest", type: :string, limit: 64, as: "sha2(`url`,256)", stored: true
    t.index [ "plan_id", "key" ], name: "index_coplan_references_on_plan_id_and_key", unique: true
    t.index [ "plan_id", "url_digest" ], name: "index_coplan_references_on_plan_id_and_url_digest", unique: true
    t.index [ "source" ], name: "index_coplan_references_on_source"
    t.index [ "target_plan_id" ], name: "index_coplan_references_on_target_plan_id"
  end

  create_table "coplan_review_requests", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "current_assignment", default: true
    t.string "current_response_id", limit: 36
    t.bigint "generation", default: 1, null: false
    t.string "plan_id", limit: 36, null: false
    t.datetime "requested_at", null: false
    t.string "requested_by_user_id", limit: 36, null: false
    t.string "requested_plan_version_id", limit: 36, null: false
    t.string "requirement", null: false
    t.string "reset_reason"
    t.string "reviewer_id", limit: 36, null: false
    t.string "status", null: false
    t.datetime "updated_at", null: false
    t.index [ "current_response_id" ], name: "index_coplan_review_requests_on_current_response_id"
    t.index [ "plan_id", "reviewer_id", "current_assignment" ], name: "index_coplan_reviews_on_current_assignment", unique: true
    t.index [ "requested_by_user_id" ], name: "fk_rails_c5db6a7f68"
    t.index [ "requested_plan_version_id" ], name: "fk_rails_9648b04dbb"
    t.index [ "reviewer_id", "status" ], name: "index_coplan_review_requests_on_reviewer_id_and_status"
  end

  create_table "coplan_review_responses", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "actor_type", null: false
    t.string "agent_name", limit: 20
    t.string "api_token_id", limit: 36
    t.string "comment_thread_id", limit: 36
    t.datetime "created_at", null: false
    t.string "decision", null: false
    t.bigint "decision_sequence"
    t.text "note"
    t.string "plan_version_id", limit: 36, null: false
    t.bigint "request_generation"
    t.string "review_request_id", limit: 36, null: false
    t.string "user_id", limit: 36, null: false
    t.index [ "api_token_id" ], name: "fk_rails_edc220f557"
    t.index [ "comment_thread_id" ], name: "fk_rails_ba6743adfa"
    t.index [ "plan_version_id" ], name: "fk_rails_2feda03aa3"
    t.index [ "review_request_id", "created_at" ], name: "index_coplan_review_responses_on_request_and_created"
    t.index [ "user_id" ], name: "fk_rails_8aa5efae11"
  end

  create_table "coplan_search_queries", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.timestamp "created_at", null: false
    t.string "query", null: false
    t.string "user_id", limit: 36, null: false
    t.index [ "user_id", "created_at" ], name: "index_coplan_search_queries_on_user_id_and_created_at"
  end

  create_table "coplan_tags", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.integer "plans_count", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index [ "name" ], name: "index_coplan_tags_on_name", unique: true
  end

  create_table "coplan_url_aliases", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "kind", default: "exact", null: false
    t.timestamp "last_resolved_at"
    t.string "path", limit: 512, null: false
    t.integer "resolve_count", default: 0, null: false
    t.string "target_path", limit: 512, null: false
    t.datetime "updated_at", null: false
    t.index [ "kind", "resolve_count", "created_at" ], name: "index_coplan_url_aliases_for_pruning"
    t.index [ "path", "kind" ], name: "index_coplan_url_aliases_on_path_and_kind", unique: true
  end

  create_table "coplan_users", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.boolean "admin", default: false, null: false
    t.string "app_theme", default: "default", null: false
    t.string "avatar_url"
    t.datetime "created_at", null: false
    t.string "email"
    t.string "external_id", null: false
    t.json "metadata"
    t.string "name", null: false
    t.json "notification_preferences"
    t.string "team"
    t.string "theme_preference", default: "system", null: false
    t.string "title"
    t.datetime "updated_at", null: false
    t.string "username"
    t.string "voice_hotkey", default: "ctrl_space", null: false
    t.index [ "email" ], name: "index_coplan_users_on_email", unique: true
    t.index [ "external_id" ], name: "index_coplan_users_on_external_id", unique: true
    t.index [ "username" ], name: "index_coplan_users_on_username", unique: true
  end

  create_table "coplan_web_push_subscriptions", id: { type: :string, limit: 36 }, charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "auth_key", limit: 100, null: false
    t.datetime "created_at", null: false
    t.text "endpoint", null: false
    t.string "endpoint_digest", limit: 64, null: false
    t.datetime "last_delivered_at"
    t.datetime "last_seen_at"
    t.integer "notifications_delivered_count", default: 0, null: false
    t.string "p256dh_key", null: false
    t.datetime "updated_at", null: false
    t.string "user_agent"
    t.string "user_id", limit: 36, null: false
    t.index [ "endpoint_digest" ], name: "index_coplan_web_push_subscriptions_on_endpoint_digest", unique: true
    t.index [ "user_id" ], name: "index_coplan_web_push_subscriptions_on_user_id"
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "coplan_agent_connection_requests", "coplan_users", column: "user_id"
  add_foreign_key "coplan_agent_events", "coplan_api_tokens", column: "api_token_id"
  add_foreign_key "coplan_agent_events", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_agent_sessions", "coplan_api_tokens", column: "api_token_id"
  add_foreign_key "coplan_agent_sessions", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_api_tokens", "coplan_api_tokens", column: "parent_id"
  add_foreign_key "coplan_api_tokens", "coplan_users", column: "user_id"
  add_foreign_key "coplan_comment_reactions", "coplan_comments", column: "comment_id"
  add_foreign_key "coplan_comment_reactions", "coplan_users", column: "user_id"
  add_foreign_key "coplan_comment_threads", "coplan_plan_versions", column: "addressed_in_plan_version_id"
  add_foreign_key "coplan_comment_threads", "coplan_plan_versions", column: "out_of_date_since_version_id"
  add_foreign_key "coplan_comment_threads", "coplan_plan_versions", column: "plan_version_id"
  add_foreign_key "coplan_comment_threads", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_comment_threads", "coplan_users", column: "created_by_user_id"
  add_foreign_key "coplan_comment_threads", "coplan_users", column: "resolved_by_user_id"
  add_foreign_key "coplan_comments", "coplan_agent_harnesses", column: "agent_harness_id"
  add_foreign_key "coplan_comments", "coplan_api_tokens", column: "api_token_id"
  add_foreign_key "coplan_comments", "coplan_comment_threads", column: "comment_thread_id"
  add_foreign_key "coplan_edit_leases", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_edit_sessions", "coplan_plan_versions", column: "plan_version_id"
  add_foreign_key "coplan_edit_sessions", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_folders", "coplan_folders", column: "parent_id"
  add_foreign_key "coplan_folders", "coplan_libraries", column: "library_id"
  add_foreign_key "coplan_folders", "coplan_users", column: "created_by_user_id"
  add_foreign_key "coplan_library_events", "coplan_api_tokens", column: "api_token_id"
  add_foreign_key "coplan_library_events", "coplan_libraries", column: "library_id"
  add_foreign_key "coplan_notification_deliveries", "coplan_notifications", column: "notification_id", on_delete: :cascade
  add_foreign_key "coplan_notifications", "coplan_comment_threads", column: "comment_thread_id"
  add_foreign_key "coplan_notifications", "coplan_comments", column: "comment_id"
  add_foreign_key "coplan_notifications", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_notifications", "coplan_review_requests", column: "review_request_id", on_delete: :cascade
  add_foreign_key "coplan_notifications", "coplan_users", column: "user_id"
  add_foreign_key "coplan_plan_collaborators", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_plan_collaborators", "coplan_users", column: "added_by_user_id"
  add_foreign_key "coplan_plan_collaborators", "coplan_users", column: "user_id"
  add_foreign_key "coplan_plan_events", "coplan_api_tokens", column: "api_token_id"
  add_foreign_key "coplan_plan_favorites", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_plan_favorites", "coplan_users", column: "user_id"
  add_foreign_key "coplan_plan_placements", "coplan_folders", column: "folder_id"
  add_foreign_key "coplan_plan_placements", "coplan_libraries", column: "library_id"
  add_foreign_key "coplan_plan_placements", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_plan_placements", "coplan_users", column: "placed_by_user_id"
  add_foreign_key "coplan_plan_reads", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_plan_tags", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_plan_tags", "coplan_tags", column: "tag_id"
  add_foreign_key "coplan_plan_versions", "coplan_api_tokens", column: "api_token_id"
  add_foreign_key "coplan_plan_versions", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_plan_viewers", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_plan_viewers", "coplan_users", column: "user_id"
  add_foreign_key "coplan_plans", "coplan_plan_types", column: "plan_type_id"
  add_foreign_key "coplan_plans", "coplan_plan_versions", column: "current_plan_version_id"
  add_foreign_key "coplan_plans", "coplan_users", column: "created_by_user_id"
  add_foreign_key "coplan_references", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_references", "coplan_plans", column: "target_plan_id"
  add_foreign_key "coplan_review_requests", "coplan_plan_versions", column: "requested_plan_version_id"
  add_foreign_key "coplan_review_requests", "coplan_plans", column: "plan_id"
  add_foreign_key "coplan_review_requests", "coplan_review_responses", column: "current_response_id", on_delete: :nullify
  add_foreign_key "coplan_review_requests", "coplan_users", column: "requested_by_user_id"
  add_foreign_key "coplan_review_requests", "coplan_users", column: "reviewer_id"
  add_foreign_key "coplan_review_responses", "coplan_api_tokens", column: "api_token_id", on_delete: :nullify
  add_foreign_key "coplan_review_responses", "coplan_comment_threads", column: "comment_thread_id", on_delete: :nullify
  add_foreign_key "coplan_review_responses", "coplan_plan_versions", column: "plan_version_id"
  add_foreign_key "coplan_review_responses", "coplan_review_requests", column: "review_request_id"
  add_foreign_key "coplan_review_responses", "coplan_users", column: "user_id"
  add_foreign_key "coplan_search_queries", "coplan_users", column: "user_id"
  add_foreign_key "coplan_web_push_subscriptions", "coplan_users", column: "user_id"
end
