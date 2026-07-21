# frozen_string_literal: true

describe Adapters::OllamaGateway do
  include_context "ollama request context"

  subject(:gateway) { described_class }

  let(:api_key) { "test-api-key" }
  let(:query) { "test query" }
  let(:url) { "https://example.com" }
  let(:web_action) { "web_fetch" }
  let(:response_body) { data[:fetch_response] }

  let(:request) { requests.first }

  describe "connection lifecycle" do
    let(:response) { instance_double(Net::HTTPResponse, code: "200", body: data[:fetch_response]) }
    let(:clients) do
      Array.new(2) { instance_double(Net::HTTP, post: response) }
    end

    it "starts a fresh configured connection for every request" do
      calls = 0
      allow(Net::HTTP).to receive(:start) do |host, port, **options, &block|
        expect([host, port]).to eq(["ollama.com", 443])
        expect(options).to include(use_ssl: true, open_timeout: 10, read_timeout: 60, write_timeout: 30)
        block.call(clients.fetch(calls)).tap { calls += 1 }
      end

      2.times { gateway.process_web_fetch!(url:) }
      expect(calls).to eq(2)
    end

    it "does not mix simultaneous fetch responses between callers" do
      urls = 5.times.map { |index| "https://example.com/#{index}" }
      starts = []
      mutex = Mutex.new
      allow(Net::HTTP).to receive(:start) do |_host, _port, **_options, &block|
        caller_url = Thread.current[:caller_url]
        client = Object.new
        client.define_singleton_method(:post) do |_path, body, _headers|
          raise "wrong request" unless JSON.parse(body).fetch("url") == caller_url

          sleep((5 - caller_url.split("/").last.to_i) * 0.005)
          Struct.new(:code, :body).new(
            "200", { title: caller_url, url: caller_url, content: "content #{caller_url}", links: [] }.to_json,
          )
        end
        mutex.synchronize { starts << caller_url }
        block.call(client)
      end

      results = urls.to_h do |caller_url|
        thread = Thread.new do
          Thread.current[:caller_url] = caller_url
          gateway.process_web_fetch!(url: caller_url)
        end
        [caller_url, thread]
      end.transform_values(&:value)

      expect(starts.sort).to eq(urls.sort)
      urls.each do |caller_url|
        expect(results.fetch(caller_url)).to include("url" => caller_url, "content" => "content #{caller_url}")
      end
    end
  end

  describe "transport error classification" do
    exception_cases = {
      open_timeout: [Net::OpenTimeout, :open_timeout],
      read_timeout: [Net::ReadTimeout, :read_timeout],
      write_timeout: [Net::WriteTimeout, :write_timeout],
      dns: [SocketError, :dns],
      ssl: [OpenSSL::SSL::SSLError, :ssl],
      transport: [EOFError, :transport],
      connection_reset: [Errno::ECONNRESET, :transport],
      broken_pipe: [Errno::EPIPE, :transport],
      refused: [Errno::ECONNREFUSED, :transport],
    }

    exception_cases.each do |name, (exception_class, category)|
      it "classifies #{name}" do
        allow(Net::HTTP).to receive(:start).and_raise(exception_class.new("failure"))

        expect { gateway.process_web_fetch!(url:) }.to raise_error(Adapters::OllamaGateway::HTTPError) do |error|
          expect(error.category).to eq(category)
        end
      end
    end

    it "classifies non-200 responses without changing the legacy message" do
      stub_request(:post, request_url).to_return(status: 503, body: "failure")

      expect { gateway.process_web_fetch!(url:) }
        .to raise_error(Adapters::OllamaGateway::HTTPError, "Error: HTTP 503 - failure") do |error|
          expect(error.category).to eq(:http_status)
        end
    end
  end

  describe ".process_web_search!" do
    let(:web_action) { "web_search" }
    let(:response_body) { data[:search_response] }
    let(:max_results) { 2 }

    it "makes a POST request to the Ollama API with the correct parameters" do
      gateway.process_web_search!(query:, max_results:)

      expect(requests.size).to eq(1)

      expect(request.uri.to_s).to eq("https://ollama.com:443/api/web_search")
      expect(request.body).to be_json_as(query: "test query", max_results: 2)
      expect(request.headers["Authorization"]).to eq("Bearer test-api-key")
      expect(request.headers["Content-Type"]).to eq("application/json")
    end

    it "returns an array of raw search results on success" do
      results = gateway.process_web_search!(query:, max_results:)

      expect(results).to be_an(Array)
      expect(results.size).to eq(2)
      expect(results.first.to_json).to be_json_as(
        title: "Example Search Result 1",
        url: "https://example.com/result1",
        content: "This is the content of the first search result.",
        related_content: [
          title: "Related Link 1",
          url: "https://example.com/related1",
        ],
      )
    end

    context "when API returns more results than max_results" do
      let(:response_body) do
        {
          results: [
            { title: "Result 1", url: "https://example.com/1", content: "Content 1",
              related_content: [], },
            { title: "Result 2", url: "https://example.com/2", content: "Content 2",
              related_content: [], },
            { title: "Result 3", url: "https://example.com/3", content: "Content 3",
              related_content: [], },
            { title: "Result 4", url: "https://example.com/4", content: "Content 4",
              related_content: [], },
          ],
        }.to_json
      end

      it "limits results to the specified max_results" do
        results = gateway.process_web_search!(query:, max_results: 2)

        expect(results.map { it["title"] }).to eq(["Result 1", "Result 2"])
      end
    end

    context "when the API request fails" do
      let(:response_status) { 500 }
      let(:response_body) { "Internal Server Error" }

      it "raises an HTTPError" do
        expect { gateway.process_web_search!(query:, max_results:) }
          .to raise_error(Adapters::OllamaGateway::HTTPError, "Error: HTTP 500 - Internal Server Error")
      end
    end

    context "when the API response is invalid JSON" do
      let(:response_body) { "{invalid json}" }

      it "preserves the parser error" do
        expect { gateway.process_web_search!(query:, max_results:) }.to raise_error(JSON::ParserError)
      end
    end

    context "when the request times out" do
      before { stub_request(:post, "https://ollama.com/api/web_search").to_timeout }

      it "raises an HTTPError for timeout" do
        expect { gateway.process_web_search!(query:, max_results:) }
          .to raise_error(Adapters::OllamaGateway::HTTPError, /HTTP Timeout:/)
      end
    end
  end

  describe ".process_web_fetch!" do
    let(:web_action) { "web_fetch" }
    let(:response_body) { data[:fetch_response] }

    let(:result) { gateway.process_web_fetch!(url:) }

    it "makes a POST request to the Ollama API with the correct parameters" do
      gateway.process_web_fetch!(url:)

      expect(requests.size).to eq(1)

      expect(request.uri.to_s).to eq("https://ollama.com:443/api/web_fetch")
      expect(request.body).to be_json_as(url: "https://example.com")
      expect(request.headers["Authorization"]).to eq("Bearer test-api-key")
      expect(request.headers["Content-Type"]).to eq("application/json")
    end

    it "returns a raw fetch result on success" do
      result = gateway.process_web_fetch!(url:)

      expect(result).to be_a(Hash)
      expect(result.to_json).to be_json_as(
        title: "Example Web Page",
        url: "https://example.com",
        content: "This is the main content of the fetched web page.",
        links: ["https://example.com", "https://example.com/about"],
      )
    end

    context "when the API request fails" do
      let(:response_status) { 404 }
      let(:response_body) { "Not Found" }

      it "raises an HTTPError" do
        expect { gateway.process_web_fetch!(url:) }
          .to raise_error(Adapters::OllamaGateway::HTTPError, "Error: HTTP 404 - Not Found")
      end
    end

    context "when the API response is invalid JSON" do
      let(:response_body) { "{invalid json}" }

      it "preserves the parser error" do
        expect { gateway.process_web_fetch!(url:) }.to raise_error(JSON::ParserError)
      end
    end

    context "when the request times out" do
      before { stub_request(:post, "https://ollama.com/api/web_fetch").to_timeout }

      it "raises an HTTPError for timeout" do
        expect { gateway.process_web_fetch!(url:) }
          .to raise_error(Adapters::OllamaGateway::HTTPError, /HTTP Timeout:/)
      end
    end

    it "emits content-free telemetry with the request correlation ID" do
      events = []
      allow(gateway).to receive(:warn) { |event| events << JSON.parse(event) }

      MCPExt::RequestContext.with_correlation_id("transport-request-id") do
        gateway.process_web_fetch!(url: "https://user:secret@example.com:8443/path?token=secret#private")
      end

      expect(events.fetch(0)).to include(
        "correlation_id" => "transport-request-id",
        "operation" => "fetch",
        "requested_url" => "https://example.com:8443/path",
        "returned_url" => url,
        "upstream_http_status" => 200,
      )
      expect(events.fetch(0).keys).not_to include("content")
      expect(events.fetch(0).to_json).not_to include("secret", "token", "private")
    end

    it "omits malformed URLs from telemetry" do
      events = []
      allow(gateway).to receive(:warn) { |event| events << JSON.parse(event) }

      gateway.process_web_fetch!(url: "https://invalid host/")

      expect(events.fetch(0)).not_to have_key("requested_url")
    end
  end
end
