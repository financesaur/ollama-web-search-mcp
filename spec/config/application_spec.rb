# frozen_string_literal: true

describe Application do
  describe ".fetch_api_key" do
    before { stub_const("Application::ENV", env_stub) }
    after { described_class.instance_variable_set(:@fetch_api_key, nil) }

    let(:env_stub) { { "OLLAMA_API_KEY" => ollama_api_key } }
    let(:ollama_api_key) { "test key" }

    it "resolves api key from env" do
      expect(described_class.fetch_api_key).to eq("test key")
    end

    context "without key in env" do
      let(:env_stub) { {} }

      it "raises an error" do
        expect { described_class.fetch_api_key }.to raise_error(KeyError)
      end
    end
  end

  describe "upstream timeouts" do
    before { stub_const("Application::ENV", env_stub) }

    let(:env_stub) do
      {
        "OLLAMA_OPEN_TIMEOUT" => "2.5",
        "OLLAMA_READ_TIMEOUT" => "0",
        "OLLAMA_WRITE_TIMEOUT" => "invalid",
      }
    end

    it "uses positive values and defaults invalid or non-positive values" do
      expect(described_class.ollama_open_timeout).to eq(2.5)
      expect(described_class.ollama_read_timeout).to eq(60)
      expect(described_class.ollama_write_timeout).to eq(30)
    end
  end
end
