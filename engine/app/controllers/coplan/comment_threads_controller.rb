module Coplan
  class CommentThreadsController < ApplicationController
    include ActionView::RecordIdentifier

    before_action :set_plan
    before_action :set_thread, only: [ :resolve, :reopen ]

    def create
      authorize!(@plan, :show?)

      thread_params = params.expect(
        comment_thread: [ :anchor_text, :anchor_context, :anchor_occurrence, :anchor_occurrence_source, :selection_revision,
                          :start_line, :end_line, :body_markdown, :source_token, :component_selection, :component_snapshot ]
      )
      thread = @plan.comment_threads.new(
        plan_version: @plan.current_plan_version,
        anchor_text: thread_params[:anchor_text].presence,
        anchor_context: thread_params[:anchor_context].presence,
        anchor_occurrence: thread_params[:anchor_occurrence].presence&.to_i,
        anchor_from_rendered_text: thread_params[:anchor_occurrence_source] == "rendered",
        selection_revision: thread_params[:selection_revision].presence&.to_i,
        source_token: thread_params[:source_token].presence,
        start_line: thread_params[:start_line].presence,
        end_line: thread_params[:end_line].presence,
        created_by_user: current_user
      )

      # Atomic: a thread without its first comment is an empty orphan whose
      # anchor still highlights.
      comment = Comment.new(comment_thread: thread, author_type: "human", author_id: current_user.id, body_markdown: thread_params[:body_markdown])
      begin
        Comments::ComponentAnnotation.call(comment:, selection: thread_params[:component_selection], file: thread_params[:component_snapshot]) do
          ActiveRecord::Base.transaction do
            # Validate the signed selection again under the edit lock after any upload.
            @plan.lock!
            thread.plan_version = @plan.current_plan_version
            thread.save!
            comment.save!
          end
        end
      rescue Comments::ComponentAnnotation::UploadError => e
        return render_comment_error(e.message, status: :service_unavailable)
      rescue ActiveRecord::RecordInvalid => e
        # Most likely an anchor that doesn't resolve — a thread that would
        # render nowhere. Refused here rather than created invisible. The
        # selection form stays open (its reset checks for success) and
        # shows the message; the voice client retries on this status with
        # its viewport fallback.
        target = if e.record.errors.of_kind?(:base, :selection_changed)
          thread_params[:source_token].present? ? "source-comment-error" : "new-comment-form-error"
        end
        return render_comment_error(e.record.errors.full_messages.to_sentence, selection_changed_target: target)
      end

      CreateNotificationsJob.perform_later(
        comment_thread_id: thread.id,
        actor_id: current_user.id,
        comment_id: comment.id,
        reason: "new_comment"
      )

      locals = { thread: thread, plan: @plan }
      # The popover contains forms; broadcast HTML is rendered requestless
      # so it never carries the actor's session token to other viewers.
      Broadcaster.append_to(@plan, target: "plan-threads", partial: "coplan/comment_threads/thread_popover", locals: locals)
      html = render_to_string(partial: "coplan/comment_threads/thread_popover", locals: locals, formats: [ :html ])
      inline_streams = [ turbo_stream.append("plan-threads", html) ]
      inline_streams << general_comments_stream if thread.anchor_kind.blank? && !thread.out_of_date?

      respond_with_stream_or_redirect(I18n.t("coplan.discussions.messages.comment_added"), streams: inline_streams)
    end

    def resolve
      authorize!(@thread, :resolve?)
      @thread.resolve!(current_user)
      CreateNotificationsJob.perform_later(comment_thread_id: @thread.id, actor_id: current_user.id, reason: "status_change")
      stream = broadcast_thread_replace(@thread)
      respond_with_stream_or_redirect(I18n.t("coplan.discussions.messages.thread_resolved"), streams: [ stream, *comment_list_streams(@thread) ])
    end

    def reopen
      authorize!(@thread, :reopen?)
      @thread.reopen!(current_user)
      CreateNotificationsJob.perform_later(comment_thread_id: @thread.id, actor_id: current_user.id, reason: "status_change")
      stream = broadcast_thread_replace(@thread)
      respond_with_stream_or_redirect(I18n.t("coplan.discussions.messages.thread_reopened"), streams: [ stream, *comment_list_streams(@thread) ])
    end

    private

    def render_comment_error(message, status: :unprocessable_content, selection_changed_target: nil)
      respond_to do |format|
        format.turbo_stream do
          streams = if selection_changed_target
            turbo_stream.update(selection_changed_target, helpers.tag.span(message, data: { selection_changed: true }))
          else
            %w[new-comment-form-error source-comment-error document-comment-error].map do |target|
              turbo_stream.update(target, message)
            end
          end
          render turbo_stream: streams, status: status
        end
        format.html { redirect_to helpers.plan_browse_path(@plan), alert: message }
      end
    end

    def set_plan
      @plan = Plan.find(params[:plan_id])
    end

    def set_thread
      @thread = @plan.comment_threads.find(params[:id])
    end

    # The actor's tab is updated inline by the HTTP response (no cable
    # round-trip); broadcasts handle every other viewer. Turbo stream
    # append/replace are idempotent when the broadcast echoes back to the
    # actor. An empty stream list still prevents Turbo from navigating
    # (which causes scroll-to-top).
    def respond_with_stream_or_redirect(message, streams: [])
      respond_to do |format|
        format.turbo_stream { render turbo_stream: streams }
        format.html { redirect_to helpers.plan_browse_path(@plan), notice: message }
      end
    end

    # Replaces a thread in place (status changed) for other viewers and
    # returns the inline stream for the actor's own response. The broadcast
    # renders requestless (the popover contains forms — request-rendered
    # HTML would leak this session's authenticity tokens to every viewer);
    # only the actor's inline copy is request-scoped.
    def broadcast_thread_replace(thread)
      locals = { thread: thread, plan: @plan }
      Broadcaster.replace_to(@plan, target: dom_id(thread), partial: "coplan/comment_threads/thread_popover", locals: locals)
      html = render_to_string(partial: "coplan/comment_threads/thread_popover", locals: locals, formats: [ :html ])
      turbo_stream.replace(dom_id(thread), html)
    end

    def general_comments_stream
      locals = { threads: @plan.comment_threads.with_kept_comments.includes(:comments).order(:created_at) }
      Broadcaster.replace_to(@plan, target: "plan-general-comment-list", partial: "coplan/plans/general_comment_list", locals: locals)
      html = render_to_string(partial: "coplan/plans/general_comment_list", locals: locals, formats: [ :html ])
      turbo_stream.replace("plan-general-comment-list", html)
    end

    def comment_list_streams(thread)
      streams = []
      streams << general_comments_stream if thread.anchor_kind.blank? && !thread.out_of_date?
      streams << detached_comments_stream if thread.out_of_date? && thread.anchor_kind.blank?
      streams
    end

    def detached_comments_stream
      locals = { threads: @plan.comment_threads.with_kept_comments.includes(:comments).order(:created_at) }
      Broadcaster.replace_to(@plan, target: "plan-detached-comments", partial: "coplan/plans/detached_comments", locals: locals)
      html = render_to_string(partial: "coplan/plans/detached_comments", locals: locals, formats: [ :html ])
      turbo_stream.replace("plan-detached-comments", html)
    end
  end
end
