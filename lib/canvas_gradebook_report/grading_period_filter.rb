# frozen_string_literal: true

require "time"

module CanvasGradebookReport
  module GradingPeriodFilter
    module_function

    def active_configured_start(period_starts, current_time)
      dates = Array(period_starts).compact.sort
      return nil if dates.empty?

      today = current_time.getlocal.to_date
      started = dates.select { |date| date <= today }
      chosen = started.empty? ? dates.first : started.last
      Time.new(chosen.year, chosen.month, chosen.day, 0, 0, 0)
    end

    def select_active_period(raw_periods, current_time)
      periods = Array(raw_periods).map { |p| build_period(p) }
      return nil if periods.empty?

      in_window = periods.select { |p| period_contains?(p, current_time) }
      open_in_window = in_window.reject(&:is_closed)
      return open_in_window.first unless open_in_window.empty?
      return in_window.first unless in_window.empty?

      open_periods = periods.reject(&:is_closed)
      return most_recent_period(open_periods, current_time) unless open_periods.empty?

      most_recent_period(periods, current_time)
    end

    def before_cutoff?(submission, assignment, cutoff_time)
      return false if cutoff_time.nil?

      effective_time = effective_assignment_time(submission, assignment)
      return false if effective_time.nil?

      effective_time < cutoff_time
    end

    def effective_assignment_time(submission, assignment)
      candidates = [
        submission["cached_due_date"],
        assignment["due_at"],
        submission["graded_at"],
        submission["submitted_at"],
        submission["posted_at"],
        assignment["unlock_at"],
        assignment["created_at"]
      ]
      candidates.each do |raw|
        parsed = parse_time(raw)
        return parsed if parsed
      end
      nil
    end

    def parse_time(value)
      return nil if value.nil? || value.to_s.strip.empty?

      Time.parse(value.to_s)
    rescue ArgumentError
      nil
    end

    def build_period(raw)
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
  end
end
