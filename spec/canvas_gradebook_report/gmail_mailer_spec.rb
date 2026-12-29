# frozen_string_literal: true

require "spec_helper"

RSpec.describe CanvasGradebookReport::GmailMailer do
  let(:creds) { instance_double(Google::Auth::UserRefreshCredentials) }
  let(:auth) { instance_double(CanvasGradebookReport::GmailAuth, authorization: creds) }
  let(:service) { instance_spy(Google::Apis::GmailV1::GmailService) }
  let(:sleeps) { [] }
  let(:mailer) do
    described_class.new(
      auth: auth,
      from: "parent@example.com",
      max_retries: 2,
      base_backoff: 0.25,
      sleeper: ->(s) { sleeps << s },
      logger: Logger.new(File::NULL),
      service: service
    )
  end

  describe "#build_rfc2822_message" do
    it "builds a valid multipart/alternative email with To, From, Subject, text, and HTML parts" do
      raw = mailer.build_rfc2822_message(
        to: ["parent@example.com", "coparent@example.com"],
        subject: "[Canvas] Alex Report",
        html_body: "<p>Hello HTML</p>",
        text_body: "Hello Plain Text"
      )

      parsed = Mail.read_from_string(raw)
      expect(parsed.to).to eq(["parent@example.com", "coparent@example.com"])
      expect(parsed.from).to eq(["parent@example.com"])
      expect(parsed.subject).to eq("[Canvas] Alex Report")
      expect(parsed.text_part.decoded).to eq("Hello Plain Text")
      expect(parsed.html_part.decoded).to eq("<p>Hello HTML</p>")
    end
  end

  describe "#send_email" do
    it "authorizes and sends the message via GmailService" do
      mailer.send_email(
        to: ["parent@example.com"],
        subject: "Test",
        html_body: "<p>Hi</p>",
        text_body: "Hi"
      )

      expect(service).to have_received(:authorization=).with(creds)
      expect(service).to have_received(:send_user_message).with("me", kind_of(Google::Apis::GmailV1::Message))
    end

    it "retries transient server errors with exponential backoff" do
      calls = 0
      allow(service).to receive(:send_user_message) do
        calls += 1
        raise Google::Apis::ServerError, "temporary" if calls == 1

        instance_double(Google::Apis::GmailV1::Message)
      end

      mailer.send_email(to: ["parent@example.com"], subject: "Test", html_body: "<p>Hi</p>", text_body: "Hi")
      expect(calls).to eq(2)
      expect(sleeps).to eq([0.25])
    end

    it "translates authorization errors into GmailAuthError" do
      allow(service).to receive(:send_user_message).and_raise(Google::Apis::AuthorizationError, "revoked")

      expect do
        mailer.send_email(to: ["parent@example.com"], subject: "Test", html_body: "<p>Hi</p>", text_body: "Hi")
      end.to raise_error(CanvasGradebookReport::GmailAuthError, /revoked/)
    end
  end
end
