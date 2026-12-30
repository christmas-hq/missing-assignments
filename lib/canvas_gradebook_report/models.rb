# frozen_string_literal: true

module CanvasGradebookReport
  module Models
    GradingPeriod = Data.define(:id, :title, :start_date, :end_date, :is_closed)

    CourseSummary = Data.define(
      :id,
      :name,
      :gradebook_url,
      :course_url,
      :grading_period_title,
      :status,
      :reason
    )

    FlaggedAssignment = Data.define(
      :course_id,
      :course_name,
      :gradebook_url,
      :assignment_id,
      :assignment_name,
      :assignment_url,
      :score,
      :points_possible,
      :due_at,
      :submitted_at,
      :status_labels,
      :workflow_state
    ) do
      def formatted_score
        score_str = score.nil? ? "—" : format_number(score)
        possible_str = points_possible.nil? ? "?" : format_number(points_possible)
        "#{score_str} / #{possible_str}"
      end

      def status_text
        status_labels.join(", ")
      end

      private

      def format_number(num)
        float_val = Float(num)
        float_val == float_val.to_i ? float_val.to_i.to_s : format("%.2f", float_val).sub(/\.?0+\z/, "")
      end
    end

    StudentReport = Data.define(
      :student_id,
      :student_name,
      :student_config,
      :generated_at,
      :grading_period_since,
      :flagged_assignments,
      :clean_courses,
      :disabled_courses,
      :excluded_courses
    ) do
      def all_clear?
        flagged_assignments.empty?
      end
    end

    CourseInspection = Data.define(
      :id,
      :name,
      :grades_enabled,
      :excluded,
      :active_grading_period,
      :grading_period_count,
      :note
    )

    StudentInspection = Data.define(:student_id, :student_name, :courses)
  end
end
