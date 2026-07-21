# frozen_string_literal: true

describe MCPExt::RequestContext do
  after { described_class.correlation_id = nil }

  it "restores nested values and cleans up after exceptions" do
    described_class.with_correlation_id("outer") do
      described_class.with_correlation_id("inner") { expect(described_class.correlation_id).to eq("inner") }
      expect(described_class.correlation_id).to eq("outer")
      expect { described_class.with_correlation_id("failure") { raise "failure" } }.to raise_error("failure")
      expect(described_class.correlation_id).to eq("outer")
    end
    expect(described_class.correlation_id).to be_nil
  end

  it "isolates correlation IDs between threads" do
    ready = Queue.new
    release = Queue.new
    threads = %w[first second].map do |id|
      Thread.new do
        described_class.with_correlation_id(id) do
          ready << id
          release.pop
          described_class.correlation_id
        end
      end
    end
    2.times { ready.pop }
    2.times { release << true }

    expect(threads.map(&:value).sort).to eq(%w[first second])
    expect(described_class.correlation_id).to be_nil
  end
end
