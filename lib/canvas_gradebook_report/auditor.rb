# frozen_string_literal: true

require "time"

module CanvasGradebookReport
  class Auditor
    FLOAT_EPSILON = 1e-9

    def initialize(client:, config:, now: -> { Time.now })
      @client = client
      @config = config
      @now = now
    end

    def audit_all(student_filter: nil)
      observees = @client.observees
      target_students = filter_configured_students(student_filter)

      target_students.map do |student_config|
        observee = resolve_observee(student_config, observees)
        audit_student(observee, student_config)
      end
    end

    def inspect_account
      observees = @client.observees
      inspections = observees.map { |obs| inspect_observee(obs) }
      { observees: observees, inspections: inspections }
    end

    def resolve_observee(student_config, observees)
      match = if student_config.id
                observees.find { |obs| obs["id"].to_i == student_config.id }
              else
                find_observee_by_name(student_config.name, observees)
              end
      return match if match

      available = observees.map { |obs| "#{obs["name"]} (id: #{obs["id"]})" }.join(", ")
      available = "none" if available.empty?
      label = student_config.name || "id=#{student_config.id}"
      raise CanvasError, "Configured student '#{label}' not found in Canvas observees (available: #{available})"
    end

    def select_active_grading_period(raw_periods, current_time = @now.call)
      periods = Array(raw_periods).map { |p| build_grading_period(p) }
      return nil if periods.empty?

      in_window = periods.select { |p| period_contains?(p, current_time) }
      open_in_window = in_window.reject(&:is_closed)
      return open_in_window.first unless open_in_window.empty?
      return in_window.first unless in_window.empty?

      open_periods = periods.reject(&:is_closed)
      return most_recent_period(open_periods, current_time) unless open_periods.empty?

      most_recent_period(periods, current_time)
    end

    private

    def filter_configured_students(student_filter)
      return @config.students if student_filter.nil? || student_filter.strip.empty?

      needle = student_filter.strip
      matched = @config.students.select do |sc|
        sc.name&.casecmp?(needle) || sc.id&.to_s == needle
      end
      return matched unless matched.empty?

      raise ConfigError, "No configured student matched --student '#{needle}'"
    end

    def find_observee_by_name(name, observees)
      observees.find do |obs|
        [obs["name"], obs["short_name"], obs["sortable_name"]].compact.any? do |candidate|
          candidate.to_s.strip.casecmp?(name)
        end
      end
    end

    def audit_student(observee, student_config)
      student_id = observee["id"].to_i
      student_name = observee["name"].to_s
      generated_at = @now.call
      courses = active_courses_for(student_id)

      flagged = []
      clean = []
      disabled = []
      excluded = []

      courses.each do |course|
        process_course(
          course: course,
          student_id: student_id,
          student_config: student_config,
          current_time: generated_at,
          flagged: flagged,
          clean: clean,
          disabled: disabled,
          excluded: excluded
        )
      end

      Models::StudentReport.new(
        student_id: student_id,
        student_name: student_name,
        student_config: student_config,
        generated_at: generated_at,
        flagged_assignments: sort_flagged(flagged),
        clean_courses: clean.sort_by { |c| c.name.downcase },
        disabled_courses: disabled.sort_by { |c| c.name.downcase },
        excluded_courses: excluded.sort_by { |c| c.name.downcase }
      )
    end

    def process_course(course:, student_id:, student_config:, current_time:, flagged:, clean:, disabled:, excluded:)
      ctx = course_context(course, student_id)

      if Config.course_excluded?(course_id: ctx[:id], course_name: ctx[:name], patterns: student_config.exclude_courses)
        excluded << build_course_summary(ctx: ctx, period_title: nil, status: :excluded, reason: "Excluded by config")
        return
      end

      grades_check = check_grades_tab(ctx[:id])
      unless grades_check[:enabled]
        disabled << build_course_summary(ctx: ctx, period_title: nil, status: :grades_disabled,
                                         reason: grades_check[:reason])
        return
      end

      audit_enabled_course(ctx: ctx, student_id: student_id, student_config: student_config,
                           current_time: current_time, flagged: flagged, clean: clean, disabled: disabled)
    end

    def course_context(course, student_id)
      course_id = course["id"].to_i
      course_url = "#{@config.canvas_url}/courses/#{course_id}"
      {
        id: course_id,
        name: course["name"].to_s.strip,
        course_url: course_url,
        gradebook_url: "#{course_url}/grades/#{student_id}"
      }
    end

    def audit_enabled_course(ctx:, student_id:, student_config:, current_time:, flagged:, clean:, disabled:)
      active_period = select_active_grading_period(@client.course_grading_periods(ctx[:id]), current_time)
      submissions = fetch_submissions(ctx[:id], student_id, active_period&.id)
      if submissions == :forbidden
        disabled << build_course_summary(ctx: ctx, period_title: active_period&.title, status: :grades_disabled,
                                         reason: "Submissions access forbidden (HTTP 403)")
        return
      end

      course_flagged = extract_flagged_assignments(
        submissions: submissions,
        course_id: ctx[:id],
        course_name: ctx[:name],
        gradebook_url: ctx[:gradebook_url],
        target_scores: student_config.target_scores
      )

      if course_flagged.empty?
        clean << build_course_summary(ctx: ctx, period_title: active_period&.title, status: :checked, reason: nil)
      else
        flagged.concat(course_flagged)
      end
    end

    def active_courses_for(student_id)
      @client.student_courses(student_id).reject do |course|
        course["access_restricted_by_date"] == true || course["name"].to_s.strip.empty?
      end
    end

    def check_grades_tab(course_id)
      tabs = @client.course_tabs(course_id)
      grades_tab = tabs.find { |tab| tab["id"].to_s.casecmp?("grades") }
      return { enabled: false, reason: "Grades tab not present" } unless grades_tab
      return { enabled: false, reason: "Grades tab is hidden" } if grades_tab["hidden"] == true

      { enabled: true, reason: nil }
    rescue CanvasForbiddenError
      { enabled: false, reason: "Course tabs access forbidden (HTTP 403)" }
    end

    def fetch_submissions(course_id, student_id, grading_period_id)
      @client.student_submissions(course_id, student_id: student_id, grading_period_id: grading_period_id)
    rescue CanvasForbiddenError
      :forbidden
    end

    def extract_flagged_assignments(submissions:, course_id:, course_name:, gradebook_url:, target_scores:)
      submissions.filter_map do |submission|
        build_flagged_assignment(
          submission: submission,
          course_id: course_id,
          course_name: course_name,
          gradebook_url: gradebook_url,
          target_scores: target_scores
        )
      end
    end

    def build_flagged_assignment(submission:, course_id:, course_name:, gradebook_url:, target_scores:)
      assignment = submission["assignment"]
      return nil unless eligible_assignment?(submission, assignment)

      is_missing = submission["missing"] == true
      score = submission["score"].nil? ? nil : Float(submission["score"])
      score_matches = !score.nil? && matches_target_score?(score, target_scores)
      return nil unless is_missing || score_matches

      fallback_url = "#{@config.canvas_url}/courses/#{course_id}/assignments/#{assignment["id"]}"
      Models::FlaggedAssignment.new(
        course_id: course_id,
        course_name: course_name,
        gradebook_url: gradebook_url,
        assignment_id: assignment["id"].to_i,
        assignment_name: assignment["name"].to_s.strip,
        assignment_url: assignment["html_url"] || fallback_url,
        score: score,
        points_possible: Float(assignment["points_possible"]),
        due_at: parse_time(assignment["due_at"]),
        submitted_at: parse_time(submission["submitted_at"]),
        status_labels: derive_status_labels(submission),
        workflow_state: submission["workflow_state"].to_s
      )
    end

    def eligible_assignment?(submission, assignment)
      return false unless assignment.is_a?(Hash)
      return false if assignment["published"] == false
      return false if submission["excused"] == true

      points = assignment["points_possible"]
      return false if points.nil? || Float(points) <= 0.0

      true
    rescue ArgumentError, TypeError
      false
    end

    def matches_target_score?(score, target_scores)
      target_scores.any? { |target| (score - target).abs <= FLOAT_EPSILON }
    end

    def derive_status_labels(submission)
      labels = []
      labels << "Missing" if submission["missing"] == true
      labels << "Late" if submission["late"] == true
      labels << "Not submitted" if submission["submitted_at"].nil? && submission["workflow_state"].to_s == "unsubmitted"
      labels << "Graded" if labels.empty? && !submission["score"].nil?
      labels << "Ungraded" if labels.empty?
      labels
    end

    def sort_flagged(flagged)
      flagged.sort_by do |item|
        due_key = item.due_at ? -item.due_at.to_i : Float::INFINITY
        [item.course_name.downcase, due_key, item.assignment_name.downcase]
      end
    end

    def build_course_summary(ctx:, period_title:, status:, reason:)
      Models::CourseSummary.new(
        id: ctx[:id],
        name: ctx[:name],
        gradebook_url: ctx[:gradebook_url],
        course_url: ctx[:course_url],
        grading_period_title: period_title,
        status: status,
        reason: reason
      )
    end

    def build_grading_period(raw)
      Models::GradingPeriod.new(
        id: raw["id"].to_i,
        title: raw["title"].to_s,
        start_date: parse_time(raw["start_date"]),
        end_date: parse_time(raw["end_date"]),
        is_closed: raw["is_closed"] == true
      )
    end

    def period_contains?(period, time)
      after_start = period.start_date.nil? || time >= period.start_date
      before_end = period.end_date.nil? || time <= period.end_date
      after_start && before_end
    end

    def most_recent_period(periods, current_time)
      started = periods.select { |p| p.start_date && p.start_date <= current_time }
      return started.max_by(&:start_date) unless started.empty?

      with_start = periods.select(&:start_date)
      return with_start.min_by(&:start_date) unless with_start.empty?

      periods.first
    end

    def parse_time(value)
      return nil if value.nil? || value.to_s.strip.empty?

      Time.parse(value.to_s)
    rescue ArgumentError
      nil
    end

    def inspect_observee(observee)
      student_id = observee["id"].to_i
      student_name = observee["name"].to_s
      matched_config = @config.students.find { |sc| sc.id == student_id || sc.name&.casecmp?(student_name) }
      exclude_patterns = matched_config ? matched_config.exclude_courses : @config.exclude_courses
      current_time = @now.call

      courses = active_courses_for(student_id).map do |course|
        inspect_course(course, exclude_patterns, current_time)
      end

      Models::StudentInspection.new(student_id: student_id, student_name: student_name, courses: courses)
    end

    def inspect_course(course, exclude_patterns, current_time)
      course_id = course["id"].to_i
      course_name = course["name"].to_s.strip
      excluded = Config.course_excluded?(course_id: course_id, course_name: course_name, patterns: exclude_patterns)
      grades_check = excluded ? { enabled: false, reason: "Excluded by config" } : check_grades_tab(course_id)
      periods = grades_check[:enabled] ? @client.course_grading_periods(course_id) : []
      active = select_active_grading_period(periods, current_time)

      Models::CourseInspection.new(
        id: course_id,
        name: course_name,
        grades_enabled: grades_check[:enabled],
        excluded: excluded,
        active_grading_period: active&.title,
        grading_period_count: periods.length,
        note: grades_check[:reason]
      )
    end
  end
end
