# frozen_string_literal: true

require "cgi"

module CanvasGradebookReport
  class ReportRenderer
    def initialize(subject_prefix: Config::DEFAULT_SUBJECT_PREFIX)
      @subject_prefix = subject_prefix
    end

    def subject_for(report)
      if report.all_clear?
        "#{@subject_prefix} #{report.student_name} Gradebook Report — All Clear"
      else
        count = report.flagged_assignments.length
        noun = count == 1 ? "Assignment" : "Assignments"
        "#{@subject_prefix} #{report.student_name} Gradebook Report — #{count} Flagged #{noun}"
      end
    end

    def render_html(report)
      parts = []
      parts << html_header(report)
      parts << (report.all_clear? ? html_all_clear : html_flagged_table(report.flagged_assignments))
      parts << html_course_list("Other Checked Courses (No Flagged Assignments)", report.clean_courses,
                                show_reason: false)
      parts << html_course_list("Courses with Grades Disabled or Unavailable", report.disabled_courses,
                                show_reason: true)
      parts << html_excluded_note(report.excluded_courses)
      parts << html_footer(report)
      parts.compact.join("\n")
    end

    def render_text(report)
      lines = text_header_lines(report)
      append_text_flagged_section(lines, report)
      append_text_course_section(lines, "OTHER CHECKED COURSES (NO FLAGGED ASSIGNMENTS):", report.clean_courses,
                                 show_reason: false)
      append_text_course_section(lines, "COURSES WITH GRADES DISABLED OR UNAVAILABLE:", report.disabled_courses,
                                 show_reason: true)
      append_text_excluded_section(lines, report.excluded_courses)

      "#{lines.join("\n").strip}\n"
    end

    def render_markdown(report)
      lines = []
      lines << "## #{report.student_name} — Canvas Gradebook Report"
      lines << ""
      since_part = if report.grading_period_since
                     " | Grading period since: #{format_short_date(report.grading_period_since)}"
                   else
                     ""
                   end
      lines << "Generated: #{format_timestamp(report.generated_at)} | " \
               "Criteria: scores `#{format_target_scores(report.student_config.target_scores)}` or `Missing`" \
               "#{since_part}"
      lines << ""

      if report.all_clear?
        lines << "**All Clear** — no matching assignments found in the active grading period."
      else
        lines << "| Course | Assignment | Score | Due Date | Submitted | Status |"
        lines << "| --- | --- | --- | --- | --- | --- |"
        report.flagged_assignments.each do |item|
          lines << markdown_row(item)
        end
      end

      append_markdown_course_section(lines, "### Other Checked Courses (No Flagged Assignments)", report.clean_courses,
                                     show_reason: false)
      append_markdown_course_section(lines, "### Courses with Grades Disabled or Unavailable", report.disabled_courses,
                                     show_reason: true)

      unless report.excluded_courses.empty?
        lines << ""
        lines << "_Excluded by config: #{report.excluded_courses.map(&:name).join(", ")}_"
      end

      "#{lines.join("\n")}\n"
    end

    def render_error_alert(error:, canvas_url:, timestamp: Time.now)
      subject = "#{@subject_prefix} Gradebook Report FAILED"
      formatted_time = format_timestamp(timestamp)
      err_class = error.class.name
      err_msg = error.message.to_s

      {
        subject: subject,
        text: error_alert_text(formatted_time, canvas_url, err_class, err_msg),
        html: error_alert_html(formatted_time, canvas_url, err_class, err_msg)
      }
    end

    private

    def text_header_lines(report)
      lines = [
        "#{report.student_name} — Canvas Gradebook Report",
        "Generated: #{format_timestamp(report.generated_at)}",
        "Criteria: Score in [#{format_target_scores(report.student_config.target_scores)}] or marked Missing"
      ]
      lines << "Grading Period Since: #{format_short_date(report.grading_period_since)}" if report.grading_period_since
      lines << ""
      lines
    end

    def append_text_flagged_section(lines, report)
      if report.all_clear?
        lines << "ALL CLEAR: No missing or target-score assignments were found in the active grading period."
        return
      end

      lines << "FLAGGED ASSIGNMENTS (#{report.flagged_assignments.length}):"
      lines << ""
      report.flagged_assignments.each_with_index do |item, idx|
        lines.concat(text_assignment_block(item, idx + 1))
        lines << ""
      end
    end

    def append_text_excluded_section(lines, excluded_courses)
      return if excluded_courses.empty?

      lines << "Excluded by configuration: #{excluded_courses.map(&:name).join(", ")}"
      lines << ""
    end

    def error_alert_text(formatted_time, canvas_url, err_class, err_msg)
      <<~TEXT
        Canvas Gradebook Report failed during its run.

        Time: #{formatted_time}
        Canvas URL: #{canvas_url}
        Error: #{err_class}: #{err_msg}

        Suggested next steps:
        1. Review the container logs on your NAS for full details.
        2. Run the diagnostic check command: docker compose run --rm app check
        3. Verify CANVAS_USERNAME and CANVAS_PASSWORD in your .env file if login failed.
      TEXT
    end

    def error_alert_html(formatted_time, canvas_url, err_class, err_msg)
      <<~HTML
        <!DOCTYPE html>
        <html>
        <body style="font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; color: #1f2937; line-height: 1.5; max-width: 720px; margin: 0 auto; padding: 16px;">
          <div style="border-left: 4px solid #dc2626; background: #fef2f2; padding: 12px 16px; border-radius: 4px;">
            <h2 style="margin: 0 0 8px 0; color: #991b1b; font-size: 18px;">Canvas Gradebook Report Failed</h2>
            <p style="margin: 4px 0;"><strong>Time:</strong> #{esc(formatted_time)}</p>
            <p style="margin: 4px 0;"><strong>Canvas URL:</strong> #{esc(canvas_url)}</p>
            <p style="margin: 4px 0;"><strong>Error:</strong> <code>#{esc(err_class)}: #{esc(err_msg)}</code></p>
          </div>
          <p style="margin-top: 16px; font-size: 14px; color: #4b5563;">
            Check your container logs or run <code>docker compose run --rm app check</code> to diagnose.
          </p>
        </body>
        </html>
      HTML
    end

    def html_header(report)
      criteria = "Score in [#{format_target_scores(report.student_config.target_scores)}] or marked Missing"
      since_html = if report.grading_period_since
                     " &middot; Since #{esc(format_short_date(report.grading_period_since))}"
                   else
                     ""
                   end
      <<~HTML
        <!DOCTYPE html>
        <html>
        <body style="font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; color: #1f2937; line-height: 1.5; max-width: 860px; margin: 0 auto; padding: 16px;">
          <h2 style="margin: 0 0 4px 0; font-size: 20px; color: #111827;">#{esc(report.student_name)} — Canvas Gradebook Report</h2>
          <p style="margin: 0 0 16px 0; font-size: 13px; color: #6b7280;">
            Generated #{esc(format_timestamp(report.generated_at))} &middot; Criteria: #{esc(criteria)}#{since_html}
          </p>
      HTML
    end

    def html_all_clear
      <<~HTML
        <div style="border-left: 4px solid #16a34a; background: #f0fdf4; padding: 12px 16px; border-radius: 4px; margin-bottom: 16px;">
          <strong style="color: #166534;">All Clear!</strong> No missing or target-score assignments were found in the active grading period.
        </div>
      HTML
    end

    def html_flagged_table(assignments)
      rows = assignments.map { |item| html_assignment_row(item) }.join("\n")
      <<~HTML
        <table style="border-collapse: collapse; width: 100%; font-size: 14px; margin-bottom: 20px;">
          <thead>
            <tr style="background: #f3f4f6; text-align: left; border-bottom: 2px solid #d1d5db;">
              <th style="padding: 8px 10px;">Course</th>
              <th style="padding: 8px 10px;">Assignment</th>
              <th style="padding: 8px 10px; white-space: nowrap;">Score</th>
              <th style="padding: 8px 10px; white-space: nowrap;">Due Date</th>
              <th style="padding: 8px 10px; white-space: nowrap;">Submitted</th>
              <th style="padding: 8px 10px;">Status</th>
            </tr>
          </thead>
          <tbody>
            #{rows}
          </tbody>
        </table>
      HTML
    end

    def html_assignment_row(item)
      <<~HTML
        <tr style="border-bottom: 1px solid #e5e7eb;">
          <td style="padding: 8px 10px;"><a href="#{esc(item.gradebook_url)}" style="color: #2563eb; text-decoration: none;">#{esc(item.course_name)}</a></td>
          <td style="padding: 8px 10px;"><a href="#{esc(item.assignment_url)}" style="color: #111827; text-decoration: underline;">#{esc(item.assignment_name)}</a></td>
          <td style="padding: 8px 10px; white-space: nowrap; font-weight: 600;">#{esc(item.formatted_score)}</td>
          <td style="padding: 8px 10px; white-space: nowrap;">#{esc(format_date(item.due_at))}</td>
          <td style="padding: 8px 10px; white-space: nowrap;">#{esc(format_date(item.submitted_at))}</td>
          <td style="padding: 8px 10px;">#{html_status_badges(item.status_labels)}</td>
        </tr>
      HTML
    end

    def html_status_badges(labels)
      labels.map do |label|
        bg, fg = badge_colors(label)
        "<span style=\"display: inline-block; padding: 2px 6px; margin-right: 4px; border-radius: 4px; " \
          "font-size: 12px; font-weight: 600; background: #{bg}; color: #{fg};\">#{esc(label)}</span>"
      end.join
    end

    def badge_colors(label)
      case label
      when "Missing" then ["#fee2e2", "#991b1b"]
      when "Late" then ["#fef3c7", "#92400e"]
      when "Not submitted" then ["#f3f4f6", "#374151"]
      else ["#e0e7ff", "#3730a3"]
      end
    end

    def html_course_list(title, courses, show_reason:)
      return nil if courses.empty?

      items = courses.map do |course|
        url = show_reason ? course.course_url : course.gradebook_url
        detail = if show_reason && course.reason
                   " <span style=\"color: #6b7280;\">(#{esc(course.reason)})</span>"
                 elsif course.grading_period_title && !course.grading_period_title.empty?
                   " <span style=\"color: #6b7280;\">(#{esc(course.grading_period_title)})</span>"
                 else
                   ""
                 end
        "<li style=\"margin: 4px 0;\">" \
          "<a href=\"#{esc(url)}\" style=\"color: #2563eb; text-decoration: none;\">#{esc(course.name)}</a>" \
          "#{detail}</li>"
      end.join("\n")

      <<~HTML
        <h3 style="margin: 16px 0 6px 0; font-size: 15px; color: #374151;">#{esc(title)}</h3>
        <ul style="margin: 0 0 12px 0; padding-left: 20px; font-size: 14px;">
          #{items}
        </ul>
      HTML
    end

    def html_excluded_note(excluded)
      return nil if excluded.empty?

      names = excluded.map { |c| esc(c.name) }.join(", ")
      "<p style=\"font-size: 12px; color: #6b7280; margin-top: 12px;\">Excluded by configuration: #{names}</p>"
    end

    def html_footer(_report)
      <<~HTML
        </body>
        </html>
      HTML
    end

    def text_assignment_block(item, index)
      [
        "#{index}. #{item.course_name} - #{item.assignment_name}",
        "   Score: #{item.formatted_score} | Status: #{item.status_text}",
        "   Due: #{format_date(item.due_at)} | Submitted: #{format_date(item.submitted_at)}",
        "   Gradebook: #{item.gradebook_url}",
        "   Assignment: #{item.assignment_url}"
      ]
    end

    def append_text_course_section(lines, heading, courses, show_reason:)
      return if courses.empty?

      lines << "" unless lines.last == ""
      lines << heading
      courses.each do |course|
        url = show_reason ? course.course_url : course.gradebook_url
        extra = if show_reason && course.reason
                  " (#{course.reason})"
                elsif course.grading_period_title && !course.grading_period_title.empty?
                  " (#{course.grading_period_title})"
                else
                  ""
                end
        lines << "  - #{course.name}#{extra}: #{url}"
      end
      lines << ""
    end

    def markdown_row(item)
      course_cell = "[#{escape_md(item.course_name)}](#{item.gradebook_url})"
      assignment_cell = "[#{escape_md(item.assignment_name)}](#{item.assignment_url})"
      "| #{course_cell} | #{assignment_cell} | #{item.formatted_score} | " \
        "#{format_date(item.due_at)} | #{format_date(item.submitted_at)} | #{escape_md(item.status_text)} |"
    end

    def append_markdown_course_section(lines, heading, courses, show_reason:)
      return if courses.empty?

      lines << ""
      lines << heading
      lines << ""
      courses.each do |course|
        url = show_reason ? course.course_url : course.gradebook_url
        extra = if show_reason && course.reason
                  " — #{course.reason}"
                elsif course.grading_period_title && !course.grading_period_title.empty?
                  " (#{course.grading_period_title})"
                else
                  ""
                end
        lines << "- [#{escape_md(course.name)}](#{url})#{extra}"
      end
    end

    def format_timestamp(time)
      return "—" unless time

      time.getlocal.strftime("%b %-d, %Y %-I:%M %p %Z")
    end

    def format_date(time)
      return "—" unless time

      time.getlocal.strftime("%b %-d, %Y %-I:%M %p")
    end

    def format_short_date(time)
      time ? time.getlocal.strftime("%b %-d, %Y") : "—"
    end

    def format_target_scores(scores)
      scores.map do |score|
        score == score.to_i ? score.to_i.to_s : score.to_s
      end.join(", ")
    end

    def esc(value)
      CGI.escapeHTML(value.to_s)
    end

    def escape_md(value)
      value.to_s.gsub("|", "\\|")
    end
  end
end
