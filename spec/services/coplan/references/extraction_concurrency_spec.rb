require "rails_helper"

RSpec.describe "Concurrent reference extraction" do
  self.use_transactional_tests = false

  after do
    truncate_tables(*(ActiveRecord::Base.connection.tables - %w[schema_migrations ar_internal_metadata]))
  end

  it "keeps one reference per URL when two extractions finish resolution together" do
    plan = create(:plan)
    content = "[first]: https://example.com/one\n[second]: https://example.com/two\n"
    ready, release = Queue.new, Queue.new
    allow(Coplan::Reference).to receive(:resolve_links).and_wrap_original do |method, *args, **kwargs|
      result = method.call(*args, **kwargs)
      ready << true
      Timeout.timeout(10) { release.pop }
      result
    end
    workers = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Coplan::References::ExtractFromContent.call(plan: Coplan::Plan.find(plan.id), content: content)
        end
      end
    end
    Timeout.timeout(10) { 2.times { ready.pop } }
    2.times { release << true }
    workers.each { |worker| expect(worker.join(20)).to be_present }
    workers.each(&:value)

    expect(plan.references.reload.pluck(:url, :key)).to match_array([
      [ "https://example.com/one", "first" ], [ "https://example.com/two", "second" ]
    ])
  ensure
    2.times { release << true } if release
    workers&.each do |worker|
      worker.kill if worker.alive?
      worker.join
    end
  end
end
