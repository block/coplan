module Coplan
  module ComponentSnapshotDownload
    private

    # Call only after the plan access check and lookup of a kept comment.
    def send_component_snapshot(comment)
      snapshot = comment&.component_snapshot
      return head :not_found unless snapshot&.attached?

      blob = snapshot.blob
      expires_in 0.seconds, public: false, must_revalidate: true
      response.strong_etag = blob.checksum
      return head :not_modified if request.fresh?(response)

      response.headers["Content-Type"] = "image/png"
      response.headers["Content-Disposition"] = "inline"
      response.headers["Content-Length"] = blob.byte_size.to_s
      self.response_body = Enumerator.new do |chunks|
        blob.download { |chunk| chunks << chunk }
      end
    end
  end
end
