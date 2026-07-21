# frozen_string_literal: true

# Main application configuration.
#
# This file sets up the environment, loads dependencies, configures the
# Zeitwerk loader, and defines application-level constants and methods.
#

require "bundler/setup"

Bundler.require(:default)

require "net/http"
require "digest"
require "securerandom"
require "stringio"

require "puma/configuration"

root_path = Pathname(File.join(__dir__, ".."))

loader = Zeitwerk::Loader.new
loader.push_dir(root_path.join("app"))
loader.push_dir(root_path.join("lib"))

loader.inflector.inflect(
  "mcp_ext" => "MCPExt",
  "json" => "JSON",
)

loader.setup

# Main application module providing configuration methods.
#
module Application
  module_function

  # Fetches the Ollama API key from environment variables
  #
  # @return [String] the Ollama API key
  # @raise [KeyError] if the OLLAMA_API_KEY environment variable is not set
  #
  # @example Get the API key
  #   api_key = Application.fetch_api_key
  #   # => "ollama-api-key-value"
  def fetch_api_key
    @fetch_api_key ||= ENV.fetch("OLLAMA_API_KEY")
  end

  # Returns the default maximum number of search results
  #
  # @return [Integer] the default maximum results (5)
  #
  # @example Get the default max results
  #   max_results = Application.max_results_by_default
  #   # => 5
  def max_results_by_default = 5

  # @return [Float] upstream TCP/TLS connection timeout in seconds
  def ollama_open_timeout = positive_float_env("OLLAMA_OPEN_TIMEOUT", 10)

  # @return [Float] upstream response read timeout in seconds
  def ollama_read_timeout = positive_float_env("OLLAMA_READ_TIMEOUT", 60)

  # @return [Float] upstream request write timeout in seconds
  def ollama_write_timeout = positive_float_env("OLLAMA_WRITE_TIMEOUT", 30)

  # Read a positive float from the environment with a safe default.
  #
  # @param name [String] environment variable name
  # @param default [Numeric] fallback value
  # @return [Float, Numeric] configured positive value or the fallback
  def positive_float_env(name, default)
    value = Float(ENV.fetch(name, default))
    value.positive? ? value : default
  rescue ArgumentError, TypeError
    default
  end

  # Returns the default HTTP server port
  #
  # @return [Integer] the default port (8080)
  #
  # @example Get the default port
  #   port = Application.default_http_server_port
  #   # => 8080
  def default_http_server_port = 8080

  # Returns the default MCP protocol version
  #
  # @return [String] the default MCP protocol version
  #
  # @example Get the default MCP protocol version
  #   protocol_version = Application.default_mcp_protocol_version
  #   # => "2025-06-18"
  def default_mcp_protocol_version = MCP::Configuration::DEFAULT_PROTOCOL_VERSION
end
