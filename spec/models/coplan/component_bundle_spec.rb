require "rails_helper"

RSpec.describe Coplan::ComponentBundle do
  self.use_transactional_tests = false

  it "pins the same new bundle once when two revisions save concurrently" do
    source = "// #{SecureRandom.uuid}"
    digest = Digest::SHA256.hexdigest(source)
    entry = { "sha256" => digest, "source" => source }
    ready, release = Queue.new, Queue.new
    allow(described_class).to receive(:insert_all).and_wrap_original do |original, rows|
      ready << true
      release.pop
      original.call(rows)
    end
    workers = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection { described_class.transaction { described_class.pin([ entry ]) } }
      end
    end
    Timeout.timeout(10) { 2.times { ready.pop } }
    2.times { release << true }
    workers.each do |worker|
      expect(worker.join(10)).to be_present
      worker.value
    end
    expect(described_class.where(id: digest).pluck(:source)).to eq([ source ])
  ensure
    2.times { release << true }
    workers&.each { |worker| worker.kill.join }
    described_class.where(id: digest).delete_all
  end
end
