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

    def active_grading_period_start(period_starts, current_time = @now.call)
      GradingPeriodFilter.active_configured_start(period_starts, current_time)
    end

    def select_active_grading_period(raw_periods, current_time = @now.call)
      GradingPeriodFilter.select_active_period(raw_periods, current_time)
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
      generated_at = @now.call
      configured_cutoff = active_grading_period_start(student_config.grading_period_starts, generated_at)
      buckets = { flagged: [], clean: [], disabled: [], excluded: [] }

      active_courses_for(student_id, generated_at).each do |course|
        process_course(course: course, student_id: student_id, student_config: student_config,
                       current_time: generated_at, configured_cutoff: configured_cutoff, buckets: buckets)
      end

      Models::StudentReport.new(
        student_id: student_id,
        student_name: observee["name"].to_s,
        student_config: student_config,
        generated_at: generated_at,
        grading_period_since: configured_cutoff,
        flagged_assignments: sort_flagged(buckets[:flagged]),
        clean_courses: buckets[:clean].sort_by { |c| c.name.downcase },
        disabled_courses: buckets[:disabled].sort_by { |c| c.name.downcase },
        excluded_courses: buckets[:excluded].sort_by { |c| c.name.downcase }
      )
    end

    def process_course(course:, student_id:, student_config:, current_time:, configured_cutoff:, buckets:)
      ctx = course_context(course, student_id)

      if Config.course_excluded?(course_id: ctx[:id], course_name: ctx[:name], patterns: student_config.exclude_courses)
        buckets[:excluded] << build_course_summary(ctx: ctx, period_title: nil, status: :excluded,
                                                   reason: "Excluded by config")
        return
      end

      grades_check = check_grades_tab(ctx[:id])
      unless grades_check[:enabled]
        buckets[:disabled] << build_course_summary(ctx: ctx, period_title: nil, status: :grades_disabled,
                                                   reason: grades_check[:reason])
        return
      end

      audit_enabled_course(ctx: ctx, student_id: student_id, student_config: student_config,
                           current_time: current_time, configured_cutoff: configured_cutoff, buckets: buckets)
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

    def audit_enabled_course(ctx:, student_id:, student_config:, current_time:, configured_cutoff:, buckets:)
      active_period = select_active_grading_period(@client.course_grading_periods(ctx[:id]), current_time)
      cutoff_time = configured_cutoff || active_period&.start_date

      submissions = fetch_submissions(ctx[:id], student_id, active_period&.id)
      if submissions == :forbidden
        buckets[:disabled] << build_course_summary(ctx: ctx, period_title: active_period&.title,
                                                   status: :grades_disabled,
                                                   reason: "Submissions access forbidden (HTTP 403)")
        return
      end

      course_flagged = extract_flagged_assignments(
        submissions: submissions,
        ctx: ctx,
        target_scores: student_config.target_scores,
        cutoff_time: cutoff_time
      )

      if course_flagged.empty?
        buckets[:clean] << build_course_summary(ctx: ctx, period_title: active_period&.title,
                                                status: :checked, reason: nil)
      else
        buckets[:flagged].concat(course_flagged)
      end
    end

    def active_courses_for(student_id, current_time = @now.call)
      @client.student_courses(student_id).reject do |course|
        inactive_course?(course, current_time)
      end
    end

    def inactive_course?(course, current_time)
      return true if course["access_restricted_by_date"] == true
      return true if course["name"].to_s.strip.empty?
      return true if course["workflow_state"].to_s == "completed"

      course_end = parse_time(course["end_at"])
      return true if course_end && course_end < current_time

      term_end = parse_time(course.dig("term", "end_at"))
      !term_end.nil? && term_end < current_time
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

    def extract_flagged_assignments(submissions:, ctx:, target_scores:, cutoff_time: nil)
      submissions.filter_map do |submission|
        build_flagged_assignment(
          submission: submission,
          ctx: ctx,
          target_scores: target_scores,
          cutoff_time: cutoff_time
        )
      end
    end

    def build_flagged_assignment(submission:, ctx:, target_scores:, cutoff_time: nil)
      assignment = submission["assignment"]
      return nil unless eligible_assignment?(submission, assignment)
      return nil if GradingPeriodFilter.before_cutoff?(submission, assignment, cutoff_time)

      score = submission["score"].nil? ? nil : Float(submission["score"])
      return nil unless flagged_submission?(submission, score, target_scores)

      Models::FlaggedAssignment.new(
        course_id: ctx[:id],
        course_name: ctx[:name],
        gradebook_url: ctx[:gradebook_url],
        assignment_id: assignment["id"].to_i,
        assignment_name: assignment["name"].to_s.strip,
        assignment_url: assignment_url_for(ctx[:id], assignment),
        score: score,
        points_possible: Float(assignment["points_possible"]),
        due_at: due_time_for(submission, assignment),
        submitted_at: parse_time(submission["submitted_at"]),
        status_labels: derive_status_labels(submission),
        workflow_state: submission["workflow_state"].to_s
      )
    end

    def flagged_submission?(submission, score, target_scores)
      submission["missing"] == true || (!score.nil? && matches_target_score?(score, target_scores))
    end

    def assignment_url_for(course_id, assignment)
      assignment["html_url"] || "#{@config.canvas_url}/courses/#{course_id}/assignments/#{assignment["id"]}"
    end

    def due_time_for(submission, assignment)
      parse_time(submission["cached_due_date"]) || parse_time(assignment["due_at"])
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

    def parse_time(value)
      GradingPeriodFilter.parse_time(value)
    end

    def inspect_observee(observee)
      student_id = observee["id"].to_i
      student_name = observee["name"].to_s
      matched_config = @config.students.find { |sc| sc.id == student_id || sc.name&.casecmp?(student_name) }
      exclude_patterns = matched_config ? matched_config.exclude_courses : @config.exclude_courses
      current_time = @now.call

      courses = active_courses_for(student_id, current_time).map do |course|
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
