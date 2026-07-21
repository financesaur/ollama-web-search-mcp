# frozen_string_literal: true

# Adapter for communicating with the Ollama web search API.
#
# Each operation opens its own HTTP connection because the adapter is shared by
# Puma threads and Net::HTTP sessions are not safe for concurrent use.
module Adapters::OllamaGateway # rubocop:disable Metrics/ModuleLength
  extend self

  # @return [String] Ollama API root
  BASE_URL = "https://ollama.com/api"
  # @return [URI] Ollama web-search endpoint
  SEARCH_URL = URI(File.join(BASE_URL, "web_search")).freeze
  # @return [URI] Ollama web-fetch endpoint
  FETCH_URL = URI(File.join(BASE_URL, "web_fetch")).freeze

  # HTTP failure with internal diagnostic metadata. The message remains the
  # legacy caller-facing contract rendered by the MCP tools.
  class HTTPError < StandardError
    attr_reader :category, :status, :correlation_id

    # @param message [String] backward-compatible caller-facing message
    # @param category [Symbol] content-free internal failure category
    # @param correlation_id [String] request correlation identifier
    # @param status [Integer, nil] upstream HTTP status
    def initialize(message, category:, correlation_id:, status: nil)
      @category = category
      @status = status
      @correlation_id = correlation_id
      super(message)
    end
  end

  # Process a web search request through the Ollama API.
  #
  # @param query [String] search query
  # @param max_results [Integer] maximum number of results
  # @return [Array<Hash>] raw search results
  def process_web_search!(query:, max_results:)
    with_request_context do
      request!(SEARCH_URL, { query:, max_results: }, operation: "search") do |parsed|
        parsed.fetch("results", []).first(max_results)
      end
    end
  end

  # Fetch one web page through the Ollama API.
  #
  # @param url [String] requested URL
  # @return [Hash] raw fetch result
  def process_web_fetch!(url:)
    with_request_context do
      request!(FETCH_URL, { url: }, operation: "fetch", requested_url: url) do |result|
        result
      end
    end
  end

  private

  # Make one request and preserve the legacy response/error contract.
  #
  # @api private
  def request!(uri, payload, operation:, requested_url: nil, &)
    context = telemetry_context(operation:, requested_url:)
    perform_operation!(uri, payload, context, &)
  rescue HTTPError => e
    telemetry(context, status: e.status, error: e.category)
    raise
  rescue JSON::ParserError
    telemetry(context, error: :malformed_json)
    raise
  rescue Net::OpenTimeout => e
    fail_request!(:open_timeout, e, context)
  rescue Net::ReadTimeout => e
    fail_request!(:read_timeout, e, context)
  rescue Net::WriteTimeout => e
    fail_request!(:write_timeout, e, context)
  rescue SocketError => e
    fail_request!(:dns, e, context)
  rescue OpenSSL::SSL::SSLError => e
    fail_request!(:ssl, e, context)
  rescue EOFError, Errno::ECONNRESET, Errno::EPIPE, Errno::ECONNREFUSED => e
    fail_request!(:transport, e, context)
  end

  def perform_operation!(uri, payload, context)
    response = perform_request(uri, payload)
    parsed = parse_response!(response, context.fetch(:correlation_id))
    yield(parsed).tap { telemetry(context, parsed:, status: response.code.to_i) }
  end

  def parse_response!(response, correlation_id)
    status = response.code.to_i
    return JSON.parse(response.body) if response.code == "200"

    raise HTTPError.new(
      "Error: HTTP #{response.code} - #{response.body}", category: :http_status, status:, correlation_id:,
    )
  end

  def perform_request(uri, payload)
    Net::HTTP.start(
      uri.hostname,
      uri.port,
      use_ssl: uri.scheme == "https",
      open_timeout: Application.ollama_open_timeout,
      read_timeout: Application.ollama_read_timeout,
      write_timeout: Application.ollama_write_timeout,
    ) { |http| http.post(uri.request_uri, payload.to_json, headers) }
  end

  def fail_request!(category, exception, context)
    telemetry(context, error: category)
    prefix = category.to_s.end_with?("timeout") ? "HTTP Timeout" : "HTTP Error"
    raise HTTPError.new("#{prefix}: #{exception.message}", category:, correlation_id: context.fetch(:correlation_id))
  end

  def with_request_context(&)
    correlation_id = MCPExt::RequestContext.correlation_id || SecureRandom.uuid
    MCPExt::RequestContext.with_correlation_id(correlation_id, &)
  end

  def telemetry_context(operation:, requested_url: nil, correlation_id: nil)
    resolved_correlation_id = correlation_id || MCPExt::RequestContext.correlation_id || SecureRandom.uuid
    {
      operation:, requested_url:, correlation_id: resolved_correlation_id,
      started: Process.clock_gettime(Process::CLOCK_MONOTONIC),
    }
  end

  def telemetry(context, parsed: nil, status: nil, error: nil) # rubocop:disable Metrics/AbcSize
    content = parsed.is_a?(Hash) && parsed["content"].is_a?(String) ? parsed["content"] : nil
    event = {
      correlation_id: context.fetch(:correlation_id), operation: context.fetch(:operation),
      requested_url: telemetry_url(context[:requested_url]),
      returned_url: telemetry_url(parsed.is_a?(Hash) ? parsed["url"] : nil),
      upstream_http_status: status,
      elapsed_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - context.fetch(:started)) * 1000).round,
      content_length: content&.bytesize, content_sha256: content && Digest::SHA256.hexdigest(content),
      error_category: error,
    }.compact
    warn(event.to_json)
  end

  def telemetry_url(value)
    uri = URI.parse(value.to_s)
    return unless %w[http https].include?(uri.scheme) && uri.host

    port = uri.port unless uri.port == uri.default_port
    safe = URI::Generic.build(scheme: uri.scheme, host: uri.host, port:, path: uri.path)
    safe.to_s
  rescue URI::InvalidURIError
    nil
  end

  def headers
    { "Content-Type" => "application/json", "Authorization" => "Bearer #{Application.fetch_api_key}" }
  end
end # rubocop:enable Metrics/ModuleLength
