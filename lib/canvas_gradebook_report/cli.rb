# frozen_string_literal: true

require "dotenv"
require "optparse"

module CanvasGradebookReport
  class CLI
    USAGE = <<~TEXT
      Usage: canvas-report <command> [options]

      Commands:
        run     Audit configured Canvas student gradebooks and email reports
        check   Verify Canvas login, list observees/courses/grading periods, and verify Gmail SMTP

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
  end
end
