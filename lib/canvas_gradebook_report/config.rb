# frozen_string_literal: true

require "date"
require "uri"
require "yaml"

module CanvasGradebookReport
  class Config
    DEFAULT_TARGET_SCORES = [0.0, 1.0].freeze
    DEFAULT_SUBJECT_PREFIX = "[Canvas]"
    DEFAULT_TOKEN_PATH = "/data/gmail_token.json"
    DEFAULT_CONFIG_PATHS = [
      "/config/config.yml",
      "config/config.yml",
      "config.yml"
    ].freeze

    StudentConfig = Data.define(:name, :id, :target_scores, :recipients, :exclude_courses, :grading_period_starts)

    attr_reader :canvas_url, :target_scores, :exclude_courses, :grading_period_starts,
                :default_recipients, :email_from, :subject_prefix, :students,
                :canvas_username, :canvas_password,
                :gmail_client_id, :gmail_client_secret, :gmail_token_path,
                :config_path

    def self.load(config_path: nil, env: ENV)
      resolved_path = resolve_config_path(config_path, env)
      raise ConfigError, "Configuration file not found: #{resolved_path}" unless File.exist?(resolved_path)

      raw = YAML.safe_load_file(resolved_path, permitted_classes: [Date], aliases: false)
      raise ConfigError, "Configuration file #{resolved_path} must contain a YAML mapping" unless raw.is_a?(Hash)

      new(raw, env: env, config_path: resolved_path)
    rescue Psych::SyntaxError => e
      raise ConfigError, "Invalid YAML in #{resolved_path}: #{e.message}"
    end

    def self.resolve_config_path(explicit_path, env)
      return explicit_path if explicit_path && !explicit_path.empty?

      env_path = env["CONFIG_PATH"]
      return env_path if env_path && !env_path.empty?

      DEFAULT_CONFIG_PATHS.find { |path| File.exist?(path) } || DEFAULT_CONFIG_PATHS.last
    end

    def self.course_excluded?(course_id:, course_name:, patterns:)
      Array(patterns).any? do |pattern|
        match_course_pattern?(pattern, course_id: course_id, course_name: course_name)
      end
    end

    def self.match_course_pattern?(pattern, course_id:, course_name:)
      return course_id.to_s == pattern.to_s if pattern.is_a?(Integer)

      text = pattern.to_s.strip
      return false if text.empty?
      return true if text.match?(/\A\d+\z/) && course_id.to_s == text

      if (match = text.match(%r{\A/(.+)/([im]*)\z}))
        flags = 0
        flags |= Regexp::IGNORECASE if match[2].include?("i")
        flags |= Regexp::MULTILINE if match[2].include?("m")
        return Regexp.new(match[1], flags).match?(course_name.to_s)
      end

      course_name.to_s.strip.casecmp?(text)
    end

    def initialize(raw, env: ENV, config_path: nil)
      @config_path = config_path
      @canvas_username = non_empty(env["CANVAS_USERNAME"])
      @canvas_password = non_empty(env["CANVAS_PASSWORD"])
      @gmail_client_id = non_empty(env["GMAIL_CLIENT_ID"])
      @gmail_client_secret = non_empty(env["GMAIL_CLIENT_SECRET"])
      @gmail_token_path = non_empty(env["GMAIL_TOKEN_PATH"]) || DEFAULT_TOKEN_PATH

      parse_canvas_section(raw["canvas"])
      parse_email_section(raw["email"])
      parse_students_section(raw["students"])
    end

    def validate_canvas_credentials!
      missing = []
      missing << "CANVAS_USERNAME" unless @canvas_username
      missing << "CANVAS_PASSWORD" unless @canvas_password
      return if missing.empty?

      raise ConfigError, "Missing required Canvas environment variable(s): #{missing.join(", ")}"
    end

    def validate_gmail_credentials!
      missing = []
      missing << "GMAIL_CLIENT_ID" unless @gmail_client_id
      missing << "GMAIL_CLIENT_SECRET" unless @gmail_client_secret
      return if missing.empty?

      raise ConfigError, "Missing required Gmail environment variable(s): #{missing.join(", ")}"
    end

    private

    def parse_canvas_section(section)
      raise ConfigError, "Missing 'canvas' section in config" unless section.is_a?(Hash)

      @canvas_url = normalize_url(section["url"])
      @target_scores = parse_scores(section["target_scores"] || DEFAULT_TARGET_SCORES)
      @exclude_courses = Array(section["exclude_courses"]).compact
      @grading_period_starts = parse_grading_period_starts(section["grading_period_starts"])
    end

    def parse_email_section(section)
      section ||= {}
      raise ConfigError, "'email' section must be a mapping" unless section.is_a?(Hash)

      @default_recipients = normalize_recipients(section["default_recipients"])
      @email_from = non_empty(section["from"])
      @subject_prefix = non_empty(section["subject_prefix"]) || DEFAULT_SUBJECT_PREFIX
    end

    def parse_students_section(list)
      unless list.is_a?(Array) && !list.empty?
        raise ConfigError,
              "At least one student must be configured under 'students'"
      end

      @students = list.map.with_index(1) { |entry, idx| build_student(entry, idx) }
    end

    def build_student(entry, idx)
      raise ConfigError, "Student entry ##{idx} must be a mapping" unless entry.is_a?(Hash)

      name = non_empty(entry["name"])
      id = entry["id"] ? Integer(entry["id"]) : nil
      raise ConfigError, "Student entry ##{idx} must specify 'name' or 'id'" if name.nil? && id.nil?

      recipients = entry.key?("recipients") ? normalize_recipients(entry["recipients"]) : @default_recipients
      if recipients.empty?
        raise ConfigError, "Student '#{name || id}' has no recipients and email.default_recipients is empty"
      end

      scores = entry.key?("target_scores") ? parse_scores(entry["target_scores"]) : @target_scores
      excludes = @exclude_courses + Array(entry["exclude_courses"]).compact
      period_starts = if entry.key?("grading_period_starts")
                        parse_grading_period_starts(entry["grading_period_starts"])
                      else
                        @grading_period_starts
                      end

      StudentConfig.new(
        name: name,
        id: id,
        target_scores: scores,
        recipients: recipients,
        exclude_courses: excludes,
        grading_period_starts: period_starts
      )
    rescue ArgumentError
      raise ConfigError, "Student entry ##{idx} has invalid numeric id: #{entry["id"].inspect}"
    end

    def normalize_url(url)
      str = non_empty(url)
      raise ConfigError, "canvas.url is required" unless str

      uri = URI.parse(str)
      unless %w[http https].include?(uri.scheme) && uri.host
        raise ConfigError, "canvas.url must be a valid http(s) URL: #{str}"
      end

      str.sub(%r{/+\z}, "")
    rescue URI::InvalidURIError => e
      raise ConfigError, "Invalid canvas.url: #{e.message}"
    end

    def parse_scores(values)
      list = Array(values)
      raise ConfigError, "target_scores must not be empty" if list.empty?

      list.map { |v| Float(v) }.uniq
    rescue ArgumentError, TypeError
      raise ConfigError, "target_scores must contain numeric values: #{values.inspect}"
    end

    def parse_grading_period_starts(values)
      return [] if values.nil?

      unless values.is_a?(Array)
        raise ConfigError, "grading_period_starts must be a list of YYYY-MM-DD dates: #{values.inspect}"
      end

      values.map { |value| parse_iso_date(value) }.uniq.sort
    end

    def parse_iso_date(value)
      return value if value.is_a?(Date) && !value.is_a?(DateTime)

      str = value.to_s.strip
      unless str.match?(/\A\d{4}-\d{2}-\d{2}\z/)
        raise ConfigError, "Invalid grading_period_starts date #{value.inspect} (expected YYYY-MM-DD)"
      end

      Date.iso8601(str)
    rescue Date::Error
      raise ConfigError, "Invalid grading_period_starts date #{value.inspect} (expected valid YYYY-MM-DD)"
    end

    def normalize_recipients(values)
      Array(values).map { |v| non_empty(v) }.compact.uniq
    end

    def non_empty(value)
      return nil if value.nil?

      str = value.to_s.strip
      str.empty? ? nil : str
    end
  end
end
