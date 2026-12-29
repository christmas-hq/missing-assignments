# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "tmpdir"

RSpec.describe CanvasGradebookReport::GmailAuth do
  let(:tmpdir) { Dir.mktmpdir }
  let(:token_path) { File.join(tmpdir, "gmail_token.json") }
  let(:fixed_now) { Time.utc(2026, 12, 27, 18, 0, 0) }
  let(:auth) do
    described_class.new(
      client_id: "test-client-id",
      client_secret: "test-client-secret",
      token_path: token_path,
      now: -> { fixed_now }
    )
  end

  after { FileUtils.rm_rf(tmpdir) }

  describe "#authorization_url" do
    it "includes gmail.send scope, offline access, consent prompt, and state" do
      url = auth.authorization_url(redirect_uri: "http://127.0.0.1:8080/callback", state: "abc123")
      params = URI.decode_www_form(URI.parse(url).query).to_h

      expect(params["scope"]).to eq("https://www.googleapis.com/auth/gmail.send")
      expect(params["access_type"]).to eq("offline")
      expect(params["prompt"]).to eq("consent")
      expect(params["state"]).to eq("abc123")
    end
  end

  describe "#parse_callback_url" do
    it "extracts code when state matches and rejects mismatches" do
      code = auth.parse_callback_url("http://127.0.0.1:8080/callback?code=auth-code-1&state=good",
                                     expected_state: "good")
      expect(code).to eq("auth-code-1")

      expect do
        auth.parse_callback_url("http://127.0.0.1:8080/callback?code=auth-code-1&state=bad", expected_state: "good")
      end.to raise_error(CanvasGradebookReport::GmailAuthError, /state mismatch/)
    end
  end

  describe "#authorization" do
    it "loads a valid non-expired token without calling Google" do
      File.write(
        token_path,
        JSON.generate(
          "access_token" => "cached-access",
          "refresh_token" => "stored-refresh",
          "expires_at" => (fixed_now + 1800).iso8601
        )
      )

      creds = auth.authorization
      expect(creds.access_token).to eq("cached-access")
      expect(creds.refresh_token).to eq("stored-refresh")
    end

    it "refreshes an expired token and persists the updated token file" do
      File.write(
        token_path,
        JSON.generate(
          "access_token" => "old-access",
          "refresh_token" => "stored-refresh",
          "expires_at" => (fixed_now - 300).iso8601
        )
      )

      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: JSON.generate(
            "access_token" => "fresh-access",
            "expires_in" => 3600,
            "token_type" => "Bearer"
          )
        )

      creds = auth.authorization
      expect(creds.access_token).to eq("fresh-access")

      saved = JSON.parse(File.read(token_path))
      expect(saved["access_token"]).to eq("fresh-access")
      expect(saved["refresh_token"]).to eq("stored-refresh")
      expect(File.stat(token_path).mode & 0o777).to eq(0o600)
    end

    it "raises actionable GmailAuthError when token file is missing" do
      expect { auth.authorization }.to raise_error(CanvasGradebookReport::GmailAuthError, /auth-gmail/)
    end
  end

  describe "#authorize_interactive! (manual mode)" do
    it "exchanges authorization code and writes token file" do
      allow(SecureRandom).to receive(:hex).with(16).and_return("fixedstate")

      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: JSON.generate(
            "access_token" => "new-access",
            "refresh_token" => "new-refresh",
            "expires_in" => 3600,
            "token_type" => "Bearer"
          )
        )

      input = StringIO.new("http://127.0.0.1:8080/callback?code=mycode&state=fixedstate\n")
      output = StringIO.new

      auth.authorize_interactive!(port: 8080, manual: true, input: input, output: output)

      expect(File.exist?(token_path)).to be(true)
      saved = JSON.parse(File.read(token_path))
      expect(saved["refresh_token"]).to eq("new-refresh")
      expect(output.string).to include("Gmail OAuth token saved")
    end
  end
end
