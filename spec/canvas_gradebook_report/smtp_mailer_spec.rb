# frozen_string_literal: true

require "spec_helper"

RSpec.describe CanvasGradebookReport::SmtpMailer do
  let(:smtp) { instance_spy(Net::SMTP) }
  let(:sleeps) { [] }
  let(:mailer) do
    described_class.new(
      username: "parent@gmail.com",
      password: "abcd efgh ijkl mnop",
      max_retries: 2,
      base_backoff: 0.25,
      sleeper: ->(s) { sleeps << s },
      logger: Logger.new(File::NULL),
      smtp_factory: ->(_h, _p) { smtp }
    )
  end

  before do
    allow(smtp).to receive(:start).and_yield(smtp)
  end

  describe "#build_rfc2822_message" do
    it "builds a valid multipart/alternative email defaulting From to GMAIL_USERNAME" do
      raw = mailer.build_rfc2822_message(
        to: ["parent@gmail.com", "coparent@example.com"],
        subject: "[Canvas] Alex Report",
        html_body: "<p>Hello HTML</p>",
        text_body: "Hello Plain Text"
      )

      parsed = Mail.read_from_string(raw)
      expect(parsed.to).to eq(["parent@gmail.com", "coparent@example.com"])
      expect(parsed.from).to eq(["parent@gmail.com"])
      expect(parsed.subject).to eq("[Canvas] Alex Report")
      expect(parsed.text_part.decoded).to eq("Hello Plain Text")
      expect(parsed.html_part.decoded).to eq("<p>Hello HTML</p>")
    end
  end

  describe "#send_email" do
    it "connects with STARTTLS + plain auth and sends the message via Net::SMTP" do
      mailer.send_email(
        to: ["parent@gmail.com"],
        subject: "Test",
        html_body: "<p>Hi</p>",
        text_body: "Hi"
      )

      expect(smtp).to have_received(:enable_starttls_auto)
      expect(smtp).to have_received(:start).with("gmail.com", "parent@gmail.com", "abcd efgh ijkl mnop", :plain)
      expect(smtp).to have_received(:send_message).with(kind_of(String), "parent@gmail.com", ["parent@gmail.com"])
    end

    it "retries transient SMTP errors with exponential backoff" do
      calls = 0
      allow(smtp).to receive(:send_message) do
        calls += 1
        raise Net::SMTPServerBusy, "451 try again later" if calls == 1

        true
      end

      mailer.send_email(to: ["parent@gmail.com"], subject: "Test", html_body: "<p>Hi</p>", text_body: "Hi")
      expect(calls).to eq(2)
      expect(sleeps).to eq([0.25])
    end

    it "translates SMTP authentication errors into GmailAuthError" do
      allow(smtp).to receive(:start).and_raise(Net::SMTPAuthenticationError, "535 BadCredentials")

      expect do
        mailer.send_email(to: ["parent@gmail.com"], subject: "Test", html_body: "<p>Hi</p>", text_body: "Hi")
      end.to raise_error(CanvasGradebookReport::GmailAuthError, /App Password/)
    end
  end

  describe "#verify_connection!" do
    it "returns ok: true when Gmail SMTP authentication succeeds" do
      result = mailer.verify_connection!
      expect(result[:ok]).to be(true)
      expect(result[:detail]).to include("smtp.gmail.com:587")
    end

    it "returns ok: false when authentication fails" do
      allow(smtp).to receive(:start).and_raise(Net::SMTPAuthenticationError, "535 BadCredentials")

      result = mailer.verify_connection!
      expect(result[:ok]).to be(false)
      expect(result[:detail]).to include("Authentication failed")
    end
  end
end
