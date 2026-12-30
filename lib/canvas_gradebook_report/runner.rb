# frozen_string_literal: true

require "logger"

module CanvasGradebookReport
  class Runner
    def initialize(config:, canvas_client: nil, gmail_auth: nil, gmail_mailer: nil,
                   renderer: nil, output: $stdout, error_output: $stderr, logger: nil, now: -> { Time.now })
      @config = config
      @output = output
      @error_output = error_output
      @logger = logger || Logger.new(@error_output, level: Logger::INFO)
      @now = now
      @renderer = renderer || ReportRenderer.new(subject_prefix: config.subject_prefix)
      @canvas_client = canvas_client
      @gmail_auth = gmail_auth
      @gmail_mailer = gmail_mailer
    end

    def run(dry_run: false, student_filter: nil)
      @config.validate_canvas_credentials!
      @config.validate_gmail_credentials! unless dry_run

      reports = fetch_reports_with_error_alert(dry_run: dry_run, student_filter: student_filter)
      deliver_reports(reports, dry_run: dry_run)
      reports
    end

    def check
      canvas_ok = check_canvas
      gmail_ok = check_gmail
      canvas_ok && gmail_ok
    end

    private

    def fetch_reports_with_error_alert(dry_run:, student_filter:)
      client = canvas_client
      client.login!
      auditor = Auditor.new(client: client, config: @config, now: @now)
      auditor.audit_all(student_filter: student_filter)
    rescue CanvasError => e
      @error_output.puts "[ERROR] Canvas audit failed: #{e.class}: #{e.message}"
      send_failure_alert(e) unless dry_run
      raise
    end

    def deliver_reports(reports, dry_run:)
      reports.each do |report|
        subject = @renderer.subject_for(report)
        recipients = report.student_config.recipients

        if dry_run
          @output.puts "=== DRY RUN ==="
          @output.puts "To: #{recipients.join(", ")}"
          @output.puts "Subject: #{subject}"
          @output.puts ""
          @output.puts @renderer.render_markdown(report)
        else
          gmail_mailer.send_email(
            to: recipients,
            subject: subject,
            html_body: @renderer.render_html(report),
            text_body: @renderer.render_text(report)
          )
          @output.puts "[INFO] Sent report for #{report.student_name} to #{recipients.join(", ")} " \
                       "(#{report.flagged_assignments.length} flagged, #{report.clean_courses.length} clean, " \
                       "#{report.disabled_courses.length} grades-disabled)"
        end
      end
    end

    def send_failure_alert(error)
      recipients = @config.default_recipients
      recipients = @config.students.flat_map(&:recipients).uniq if recipients.empty?
      return if recipients.empty?

      alert = @renderer.render_error_alert(error: error, canvas_url: @config.canvas_url, timestamp: @now.call)
      gmail_mailer.send_email(
        to: recipients,
        subject: alert[:subject],
        html_body: alert[:html],
        text_body: alert[:text]
      )
      @error_output.puts "[INFO] Sent Canvas failure alert email to #{recipients.join(", ")}"
    rescue Error => e
      @error_output.puts "[WARN] Also failed to send failure alert email: #{e.class}: #{e.message}"
    end

    def check_canvas
      @output.puts "Canvas URL: #{@config.canvas_url}"
      @config.validate_canvas_credentials!

      client = canvas_client
      user = client.login!
      @output.puts "[OK] Canvas session login succeeded as #{user["name"]} (id: #{user["id"]})"

      auditor = Auditor.new(client: client, config: @config, now: @now)
      unless @config.grading_period_starts.empty?
        active_start = auditor.active_grading_period_start(@config.grading_period_starts)
        starts_list = @config.grading_period_starts.map(&:iso8601).join(", ")
        @output.puts "Grading period starts: #{starts_list} (active cutoff: #{active_start.strftime("%Y-%m-%d")})"
      end
      info = auditor.inspect_account
      print_account_inspection(info)
      true
    rescue Error => e
      @error_output.puts "[FAIL] Canvas check failed: #{e.class}: #{e.message}"
      false
    end

    def print_account_inspection(info)
      observees = info[:observees]
      if observees.empty?
        @output.puts "[WARN] No observees found on this Canvas account."
        return
      end

      @output.puts "Observees (#{observees.length}):"
      info[:inspections].each do |inspection|
        @output.puts "  - #{inspection.student_name} (id: #{inspection.student_id})"
        print_course_inspections(inspection.courses)
      end
    end

    def print_course_inspections(courses)
      if courses.empty?
        @output.puts "      (no active courses)"
        return
      end

      courses.each do |course|
        status = if course.excluded
                   "EXCLUDED"
                 elsif course.grades_enabled
                   period = course.active_grading_period ? "period: #{course.active_grading_period}" : "no periods"
                   "OK (#{period})"
                 else
                   "GRADES DISABLED (#{course.note})"
                 end
        @output.puts "      * [#{course.id}] #{course.name} — #{status}"
      end
    end

    def check_gmail
      @config.validate_gmail_credentials!
      status = gmail_auth.token_status
      if status[:ok]
        @output.puts "[OK] Gmail OAuth: #{status[:detail]}"
        true
      else
        @error_output.puts "[FAIL] Gmail OAuth: #{status[:detail]}"
        false
      end
    rescue Error => e
      @error_output.puts "[FAIL] Gmail check failed: #{e.class}: #{e.message}"
      false
    end

    def canvas_client
      @canvas_client ||= CanvasClient.new(
        base_url: @config.canvas_url,
        username: @config.canvas_username,
        password: @config.canvas_password,
        logger: @logger
      )
    end

    def gmail_auth
      @gmail_auth ||= GmailAuth.new(
        client_id: @config.gmail_client_id,
        client_secret: @config.gmail_client_secret,
        token_path: @config.gmail_token_path,
        now: @now
      )
    end

    def gmail_mailer
      @gmail_mailer ||= GmailMailer.new(
        auth: gmail_auth,
        from: @config.email_from,
        logger: @logger
      )
    end
  end
end
