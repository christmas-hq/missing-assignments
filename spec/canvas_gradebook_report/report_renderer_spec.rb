# frozen_string_literal: true

require "spec_helper"

RSpec.describe CanvasGradebookReport::ReportRenderer do
  subject(:renderer) { described_class.new(subject_prefix: "[Canvas]") }

  let(:student_config) do
    CanvasGradebookReport::Config::StudentConfig.new(
      name: "Alex Student",
      id: 777,
      target_scores: [0.0, 1.0],
      recipients: ["parent@example.com"],
      exclude_courses: [],
      grading_period_starts: [Date.new(2026, 10, 14)]
    )
  end

  let(:flagged_item) do
    CanvasGradebookReport::Models::FlaggedAssignment.new(
      course_id: 101,
      course_name: "Algebra & <Math>",
      gradebook_url: "https://school.instructure.com/courses/101/grades/777",
      assignment_id: 1001,
      assignment_name: "Worksheet #5",
      assignment_url: "https://school.instructure.com/courses/101/assignments/1001",
      score: 0.0,
      points_possible: 10.0,
      due_at: Time.utc(2026, 12, 20, 18, 0, 0),
      submitted_at: nil,
      status_labels: ["Missing", "Not submitted"],
      workflow_state: "unsubmitted"
    )
  end

  let(:clean_course) do
    CanvasGradebookReport::Models::CourseSummary.new(
      id: 102,
      name: "Biology",
      gradebook_url: "https://school.instructure.com/courses/102/grades/777",
      course_url: "https://school.instructure.com/courses/102",
      grading_period_title: "Quarter 2",
      status: :checked,
      reason: nil
    )
  end

  let(:disabled_course) do
    CanvasGradebookReport::Models::CourseSummary.new(
      id: 103,
      name: "Student Hub",
      gradebook_url: "https://school.instructure.com/courses/103/grades/777",
      course_url: "https://school.instructure.com/courses/103",
      grading_period_title: nil,
      status: :grades_disabled,
      reason: "Grades tab is hidden"
    )
  end

  let(:report) do
    CanvasGradebookReport::Models::StudentReport.new(
      student_id: 777,
      student_name: "Alex Student",
      student_config: student_config,
      generated_at: Time.utc(2026, 12, 27, 22, 0, 0),
      grading_period_since: Time.new(2026, 10, 14, 0, 0, 0),
      flagged_assignments: [flagged_item],
      clean_courses: [clean_course],
      disabled_courses: [disabled_course],
      excluded_courses: []
    )
  end

  let(:all_clear_report) do
    report.with(flagged_assignments: [])
  end

  describe "#subject_for" do
    it "formats singular, plural, and All Clear subjects" do
      expect(renderer.subject_for(report)).to eq("[Canvas] Alex Student Gradebook Report — 1 Flagged Assignment")
      expect(renderer.subject_for(report.with(flagged_assignments: [flagged_item, flagged_item])))
        .to eq("[Canvas] Alex Student Gradebook Report — 2 Flagged Assignments")
      expect(renderer.subject_for(all_clear_report)).to eq("[Canvas] Alex Student Gradebook Report — All Clear")
    end
  end

  describe "#render_html" do
    it "renders an escaped HTML table with clickable links and separate course sections" do
      html = renderer.render_html(report)

      expect(html).to include("Since Oct 14, 2026")
      expect(html).to include("Algebra &amp; &lt;Math&gt;")
      expect(html).to include('href="https://school.instructure.com/courses/101/grades/777"')
      expect(html).to include('href="https://school.instructure.com/courses/101/assignments/1001"')
      expect(html).to include("0 / 10")
      expect(html).to include("Other Checked Courses")
      expect(html).to include("Courses with Grades Disabled or Unavailable")
      expect(html).to include("Grades tab is hidden")
    end

    it "renders an All Clear callout when no assignments are flagged" do
      html = renderer.render_html(all_clear_report)
      expect(html).to include("All Clear!")
      expect(html).not_to include("<table")
    end
  end

  describe "#render_text" do
    it "produces clean plain text without Markdown or HTML syntax" do
      text = renderer.render_text(report)

      expect(text).to include("Grading Period Since: Oct 14, 2026")
      expect(text).to include("FLAGGED ASSIGNMENTS (1):")
      expect(text).to include("Gradebook: https://school.instructure.com/courses/101/grades/777")
      expect(text).to include("OTHER CHECKED COURSES (NO FLAGGED ASSIGNMENTS):")
      expect(text).to include("COURSES WITH GRADES DISABLED OR UNAVAILABLE:")
      expect(text).not_to match(/\*\*|\]\(|<a |<table/)
    end
  end

  describe "#render_markdown" do
    it "produces a Markdown table with clickable links" do
      md = renderer.render_markdown(report)
      expect(md).to include("| Course | Assignment | Score | Due Date | Submitted | Status |")
      expect(md).to include("[Algebra & <Math>](https://school.instructure.com/courses/101/grades/777)")
      expect(md).to include("### Courses with Grades Disabled or Unavailable")
    end
  end

  describe "#render_error_alert" do
    it "returns subject, HTML, and clean plain-text alert" do
      alert = renderer.render_error_alert(
        error: CanvasGradebookReport::CanvasAuthError.new("Login failed"),
        canvas_url: "https://school.instructure.com",
        timestamp: Time.utc(2026, 12, 27, 22, 0, 0)
      )

      expect(alert[:subject]).to eq("[Canvas] Gradebook Report FAILED")
      expect(alert[:text]).to include("Login failed")
      expect(alert[:text]).not_to include("<div")
      expect(alert[:html]).to include("Canvas Gradebook Report Failed")
    end
  end
end
