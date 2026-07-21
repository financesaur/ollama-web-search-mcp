# frozen_string_literal: true

# Thread-local correlation context shared by the HTTP transport and gateway.
module MCPExt::RequestContext
  # @return [Symbol] thread-local storage key
  KEY = :ollama_web_search_correlation_id

  module_function

  # @return [String, nil] active request correlation identifier
  def correlation_id = Thread.current[KEY]

  # @param value [String, nil] request correlation identifier
  # @return [String, nil] assigned value
  def correlation_id=(value)
    Thread.current[KEY] = value
  end

  # Run a block with a scoped correlation identifier.
  #
  # @param value [String] request correlation identifier
  # @yield code executing within the request scope
  # @return [Object] block result
  def with_correlation_id(value)
    previous = correlation_id
    self.correlation_id = value
    yield
  ensure
    self.correlation_id = previous
  end
end
