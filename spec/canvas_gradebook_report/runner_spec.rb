# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe CanvasGradebookReport::Runner do
  let(:config) do
    CanvasGradebookReport::Config.new(
      {
        "canvas" => { "url" => "https://school.instructure.com" },
        "email" => { "default_recipients" => ["parent@example.com"] },
        "students" => [{ "name" => "Alex Student" }]
      },
      env: {
        "CANVAS_USERNAME" => "parent@example.com",
        "CANVAS_PASSWORD" => "secret",
        "GMAIL_CLIENT_ID" => "cid",
        "GMAIL_CLIENT_SECRET" => "csecret"
      }
    )
  end

  let(:canvas_client) { instance_double(CanvasGradebookReport::CanvasClient) }
  let(:gmail_auth) { instance_double(CanvasGradebookReport::GmailAuth) }
  let(:gmail_mailer) { instance_spy(CanvasGradebookReport::GmailMailer) }
  let(:output) { StringIO.new }
  let(:error_output) { StringIO.new }
  let(:runner) do
    described_class.new(
      config: config,
      canvas_client: canvas_client,
      gmail_auth: gmail_auth,
      gmail_mailer: gmail_mailer,
      output: output,
      error_output: error_output,
      now: -> { Time.utc(2026, 12, 27, 22, 0, 0) }
    )
  end

  before do
    allow(canvas_client).to receive_messages(
      login!: { "id" => 1, "name" => "Parent" },
      observees: [{ "id" => 777, "name" => "Alex Student" }],
      student_courses: [{ "id" => 101, "name" => "Math" }],
      course_tabs: [{ "id" => "grades", "hidden" => false }],
      course_grading_periods: [],
      student_submissions: []
    )
  end

  describe "#run" do
    it "emails an All Clear report when no assignments are flagged" do
      runner.run(dry_run: false)

      expect(gmail_mailer).to have_received(:send_email).with(
        to: ["parent@example.com"],
        subject: "[Canvas] Alex Student Gradebook Report — All Clear",
        html_body: include("All Clear!"),
        text_body: include("ALL CLEAR")
      )
      expect(output.string).to include("Sent report for Alex Student")
    end

    it "prints Markdown to stdout without sending email in dry-run mode" do
      runner.run(dry_run: true)

      expect(gmail_mailer).not_to have_received(:send_email)
      expect(output.string).to include("=== DRY RUN ===")
      expect(output.string).to include("**All Clear**")
    end

    it "sends a failure-alert email via Gmail when Canvas login fails and re-raises" do
      allow(canvas_client).to receive(:login!).and_raise(CanvasGradebookReport::CanvasAuthError, "Bad password")

      expect { runner.run(dry_run: false) }.to raise_error(CanvasGradebookReport::CanvasAuthError)
      expect(gmail_mailer).to have_received(:send_email).with(
        to: ["parent@example.com"],
        subject: "[Canvas] Gradebook Report FAILED",
        html_body: include("Bad password"),
        text_body: include("Bad password")
      )
      expect(error_output.string).to include("Sent Canvas failure alert email")
    end
  end

  describe "#check" do
    it "prints Canvas observees/courses and Gmail OAuth status" do
      allow(gmail_auth).to receive(:token_status).and_return(ok: true, detail: "Valid token")

      expect(runner.check).to be(true)
      expect(output.string).to include("[OK] Canvas session login succeeded")
      expect(output.string).to include("Alex Student (id: 777)")
      expect(output.string).to include("[OK] Gmail OAuth: Valid token")
    end
  end
end
