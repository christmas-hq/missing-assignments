# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe CanvasGradebookReport::CLI do
  let(:output) { StringIO.new }
  let(:error_output) { StringIO.new }
  let(:cli) do
    described_class.new(
      input: StringIO.new,
      output: output,
      error_output: error_output,
      env: {},
      load_dotenv: false
    )
  end

  it "prints usage and exits 0 for --help" do
    expect(cli.run(["--help"])).to eq(0)
    expect(output.string).to include("Usage: canvas-report <command>")
  end

  it "returns exit code 1 for unknown commands" do
    expect(cli.run(["bogus"])).to eq(1)
    expect(error_output.string).to include("Unknown command: bogus")
  end

  it "returns exit code 1 with clear message when config file is missing" do
    expect(cli.run(["run", "--config", "/nonexistent/config.yml"])).to eq(1)
    expect(error_output.string).to include("Configuration file not found")
  end
end
