# frozen_string_literal: true

require "dotenv"
require "optparse"

module CanvasGradebookReport
  class CLI
    USAGE = <<~TEXT
      Usage: canvas-report <command> [options]

      Commands:
        run         Audit configured Canvas student gradebooks and email reports
        check       Verify Canvas login, list observees/courses/grading periods, and verify Gmail OAuth
        auth-gmail  Run one-time interactive Gmail OAuth2 authorization and save refresh token

      Run `canvas-report <command> --help` for command-specific options.
    TEXT

    def initialize(input: $stdin, output: $stdout, error_output: $stderr, env: ENV, load_dotenv: true)
      @input = input
      @output = output
      @error_output = error_output
      @env = env
      @load_dotenv = load_dotenv
    end

    def run(argv)
      Dotenv.load if @load_dotenv
      args = argv.dup
      command = args.shift

      case command
      when "run" then handle_run(args)
      when "check" then handle_check(args)
      when "auth-gmail" then handle_auth_gmail(args)
      when nil, "-h", "--help", "help"
        @output.puts USAGE
        0
      else
        @error_output.puts "Unknown command: #{command}"
        @error_output.puts USAGE
        1
      end
    rescue OptionParser::ParseError, Error => e
      @error_output.puts "Error: #{e.message}"
      1
    end

    private

    def handle_run(args)
      options = { dry_run: false, student: nil, config_path: nil }
      parser = OptionParser.new do |opts|
        opts.banner = "Usage: canvas-report run [options]"
        opts.on("--dry-run", "Print Markdown reports to stdout without sending email") { options[:dry_run] = true }
        opts.on("--student NAME_OR_ID", "Audit only the matching configured student") { |v| options[:student] = v }
        opts.on("--config PATH", "Path to config.yml") { |v| options[:config_path] = v }
      end
      parser.parse!(args)

      config = Config.load(config_path: options[:config_path], env: @env)
      runner = Runner.new(config: config, output: @output, error_output: @error_output)
      runner.run(dry_run: options[:dry_run], student_filter: options[:student])
      0
    end

    def handle_check(args)
      options = { config_path: nil }
      parser = OptionParser.new do |opts|
        opts.banner = "Usage: canvas-report check [options]"
        opts.on("--config PATH", "Path to config.yml") { |v| options[:config_path] = v }
      end
      parser.parse!(args)

      config = Config.load(config_path: options[:config_path], env: @env)
      runner = Runner.new(config: config, output: @output, error_output: @error_output)
      runner.check ? 0 : 1
    end

    def handle_auth_gmail(args)
      options = { port: 8080, manual: false, token_path: nil }
      parser = OptionParser.new do |opts|
        opts.banner = "Usage: canvas-report auth-gmail [options]"
        opts.on("--port PORT", Integer, "Local callback port (default: 8080)") { |v| options[:port] = v }
        opts.on("--manual", "Paste redirect URL manually (for headless SSH/NAS sessions)") { options[:manual] = true }
        opts.on("--token-path PATH", "Path to write gmail_token.json") { |v| options[:token_path] = v }
      end
      parser.parse!(args)

      client_id = @env["GMAIL_CLIENT_ID"].to_s.strip
      client_secret = @env["GMAIL_CLIENT_SECRET"].to_s.strip
      if client_id.empty? || client_secret.empty?
        raise ConfigError, "GMAIL_CLIENT_ID and GMAIL_CLIENT_SECRET must be set in environment or .env"
      end

      token_path = options[:token_path] || @env["GMAIL_TOKEN_PATH"]
      token_path = Config::DEFAULT_TOKEN_PATH if token_path.nil? || token_path.strip.empty?

      auth = GmailAuth.new(client_id: client_id, client_secret: client_secret, token_path: token_path)
      auth.authorize_interactive!(port: options[:port], manual: options[:manual], input: @input, output: @output)
      0
    end
  end
end
