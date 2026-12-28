require "spec_helper"
require "json"
require "open3"
require "rbconfig"
require "socket"
require "timeout"

# coplan-attach is a top-level script, so run it for real against a small
# HTTP server that answers the way Coplan does when a process has no free
# wait slot.
RSpec.describe "coplan-attach" do
  let(:script) { File.expand_path("../../engine/agent_tools/coplan-attach", __dir__) }
  let(:event) { { id: "0192f5a0-0000-7000-8000-000000000001", type: "comment.created", plan_id: "plan-1", payload: {} } }

  def respond(client, status, headers, body)
    head = headers.merge("Content-Length" => body.bytesize.to_s, "Connection" => "close")
    client.write("HTTP/1.1 #{status}\r\n#{head.map { |name, value| "#{name}: #{value}\r\n" }.join}\r\n#{body}")
  end

  # Serves each request in turn from `stream_responses` (GET .../events)
  # and answers every other request (the ack) with 200.
  def with_server(stream_responses)
    server = TCPServer.new("127.0.0.1", 0)
    requests = Queue.new
    thread = Thread.new do
      loop do
        client = server.accept
        request_line = client.gets.to_s
        headers = {}
        while (line = client.gets) && line != "\r\n"
          name, value = line.split(":", 2)
          headers[name.downcase] = value.strip
        end
        client.read(headers["content-length"].to_i) if headers["content-length"]
        requests << [ request_line.split[0, 2].join(" "), headers["accept"] ]

        if request_line.include?("/api/v1/agent/events ") || request_line.include?("/api/v1/agent/events?")
          status, response_headers, body = stream_responses.shift
          respond(client, status, response_headers, body)
        else
          respond(client, "200 OK", { "Content-Type" => "application/json" }, '{"acked":1}')
        end
        client.close
      end
    end
    yield server.addr[1], requests
  ensure
    thread&.kill
    server&.close
  end

  def run_attach(port)
    Timeout.timeout(30) do
      Open3.capture3(RbConfig.ruby, script, "--plan", "plan-1", "--base", "http://127.0.0.1:#{port}",
        "--token", "test-token", "--no-session", "--no-claim", "--once", "--json", "--timeout", "20")
    end
  end

  it "waits out a busy server's Retry-After and reconnects instead of exiting" do
    busy = [ "503 Service Unavailable", { "Retry-After" => "1", "Content-Type" => "application/json" },
      { error: "Too many attached agents on this server" }.to_json ]
    stream = [ "200 OK", { "Content-Type" => "text/event-stream" },
      "id: #{event[:id]}\nevent: comment.created\ndata: #{event.to_json}\n\n" ]

    with_server([ busy, stream ]) do |port, requests|
      started = Time.now
      stdout, stderr, status = run_attach(port)

      expect(status.exitstatus).to eq(0), stderr
      expect(Time.now - started).to be >= 1
      expect(stderr).to include("server busy, reconnecting in 1s")
      expect(JSON.parse(stdout.lines.last)["id"]).to eq(event[:id])

      seen = []
      seen << requests.pop until requests.empty?
      expect(seen.count { |line, accept| line.start_with?("GET /api/v1/agent/events") && accept == "text/event-stream" }).to eq(2)
      expect(seen.map(&:first)).to include("POST /api/v1/agent/events/ack")
    end
  end

  it "still gives up on a 503 that does not say when to retry" do
    outage = [ "503 Service Unavailable", { "Content-Type" => "text/html" }, "<h1>down</h1>" ]

    with_server([ outage ]) do |port, _requests|
      _stdout, stderr, status = run_attach(port)

      expect(status.exitstatus).to eq(1)
      expect(stderr).to include("server said 503")
    end
  end
end
