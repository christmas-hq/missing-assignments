# frozen_string_literal: true

require "spec_helper"
require "tempfile"

RSpec.describe CanvasGradebookReport::Config do
  let(:valid_raw) do
    {
      "canvas" => {
        "url" => "https://school.instructure.com///",
        "target_scores" => [0, 1],
        "exclude_courses" => ["Homeroom", "/Advisory/i", 999],
        "grading_period_starts" => %w[2026-10-14 2026-08-12 2027-01-06]
      },
      "email" => {
        "default_recipients" => ["parent@example.com"],
        "from" => "parent@example.com",
        "subject_prefix" => "[Grades]"
      },
      "students" => [
        { "name" => "Alex Student" },
        {
          "name" => "Sam Student",
          "id" => 42,
          "target_scores" => [0, 1, 2],
          "recipients" => ["coparent@example.com"],
          "exclude_courses" => ["Library"]
        }
      ]
    }
  end

  let(:env) do
    {
      "CANVAS_USERNAME" => "parent@example.com",
      "CANVAS_PASSWORD" => "secret",
      "GMAIL_CLIENT_ID" => "client-id",
      "GMAIL_CLIENT_SECRET" => "client-secret",
      "GMAIL_TOKEN_PATH" => "/tmp/gmail_token.json"
    }
  end

  describe "#initialize" do
    it "normalizes global canvas and email settings" do
      config = described_class.new(valid_raw, env: env)

      expect(config.canvas_url).to eq("https://school.instructure.com")
      expect(config.target_scores).to eq([0.0, 1.0])
      expect(config.grading_period_starts).to eq([Date.new(2026, 8, 12), Date.new(2026, 10, 14), Date.new(2027, 1, 6)])
      expect(config.subject_prefix).to eq("[Grades]")
      expect(config.gmail_token_path).to eq("/tmp/gmail_token.json")
    end

    it "inherits global defaults and applies per-student overrides" do
      alex, sam = described_class.new(valid_raw, env: env).students

      expect(alex.name).to eq("Alex Student")
      expect(alex.target_scores).to eq([0.0, 1.0])
      expect(alex.recipients).to eq(["parent@example.com"])
      expect(alex.exclude_courses).to eq(["Homeroom", "/Advisory/i", 999])

      expect(sam.id).to eq(42)
      expect(sam.target_scores).to eq([0.0, 1.0, 2.0])
      expect(sam.recipients).to eq(["coparent@example.com"])
      expect(sam.exclude_courses).to eq(["Homeroom", "/Advisory/i", 999, "Library"])
    end

    it "raises ConfigError on invalid canvas.url" do
      valid_raw["canvas"]["url"] = "ftp://bad.example.com"
      expect { described_class.new(valid_raw, env: env) }
        .to raise_error(CanvasGradebookReport::ConfigError, /http\(s\) URL/)
    end

    it "raises ConfigError on invalid grading_period_starts format" do
      valid_raw["canvas"]["grading_period_starts"] = ["10/14/2026"]
      expect { described_class.new(valid_raw, env: env) }
        .to raise_error(CanvasGradebookReport::ConfigError, /YYYY-MM-DD/)
    end

    it "raises ConfigError when a student has no recipients and no default_recipients" do
      valid_raw["email"]["default_recipients"] = []
      expect { described_class.new(valid_raw, env: env) }
        .to raise_error(CanvasGradebookReport::ConfigError, /no recipients/)
    end
  end

  describe ".load" do
    it "loads configuration from a YAML file including unquoted YYYY-MM-DD dates" do
      Tempfile.create(["config", ".yml"]) do |file|
        file.write(<<~YAML)
          canvas:
            url: https://school.instructure.com
            grading_period_starts:
              - 2026-08-12
              - 2026-10-14
          email:
            default_recipients:
              - parent@example.com
          students:
            - name: Alex Student
        YAML
        file.flush

        config = described_class.load(config_path: file.path, env: env)
        expect(config.canvas_url).to eq("https://school.instructure.com")
        expect(config.grading_period_starts).to eq([Date.new(2026, 8, 12), Date.new(2026, 10, 14)])
      end
    end

    it "raises ConfigError if file does not exist" do
      expect { described_class.load(config_path: "/nonexistent/config.yml", env: env) }
        .to raise_error(CanvasGradebookReport::ConfigError, /not found/)
    end
  end

  describe ".course_excluded?" do
    let(:patterns) { ["Homeroom", "/advisory/i", 505, "707"] }

    it "matches exact names case-insensitively, regexes, and numeric IDs" do
      expect(described_class.course_excluded?(course_id: 1, course_name: "homeroom", patterns: patterns)).to be(true)
      expect(described_class.course_excluded?(course_id: 2, course_name: "7th Grade ADVISORY",
                                              patterns: patterns)).to be(true)
      expect(described_class.course_excluded?(course_id: 505, course_name: "Math", patterns: patterns)).to be(true)
      expect(described_class.course_excluded?(course_id: 707, course_name: "Art", patterns: patterns)).to be(true)
      expect(described_class.course_excluded?(course_id: 808, course_name: "Biology", patterns: patterns)).to be(false)
    end
  end

  describe "credential validation" do
    it "raises ConfigError when Canvas or Gmail env vars are missing" do
      config = described_class.new(valid_raw, env: {})
      expect { config.validate_canvas_credentials! }
        .to raise_error(CanvasGradebookReport::ConfigError, /CANVAS_USERNAME, CANVAS_PASSWORD/)
      expect { config.validate_gmail_credentials! }
        .to raise_error(CanvasGradebookReport::ConfigError, /GMAIL_CLIENT_ID, GMAIL_CLIENT_SECRET/)
    end
  end
end
