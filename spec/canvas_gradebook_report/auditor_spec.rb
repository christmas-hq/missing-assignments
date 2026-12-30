# frozen_string_literal: true

require "spec_helper"

RSpec.describe CanvasGradebookReport::Auditor do
  let(:config) do
    CanvasGradebookReport::Config.new(
      {
        "canvas" => {
          "url" => "https://school.instructure.com",
          "target_scores" => [0, 1],
          "exclude_courses" => ["Homeroom"]
        },
        "email" => { "default_recipients" => ["parent@example.com"] },
        "students" => [{ "name" => "Alex Student" }]
      },
      env: {}
    )
  end

  let(:client) { instance_double(CanvasGradebookReport::CanvasClient) }
  let(:fixed_now) { Time.utc(2026, 12, 27, 18, 0, 0) }
  let(:auditor) { described_class.new(client: client, config: config, now: -> { fixed_now }) }

  let(:observees) { [{ "id" => 777, "name" => "Alex Student" }] }
  let(:courses) do
    [
      { "id" => 101, "name" => "Algebra 1" },
      { "id" => 102, "name" => "Biology" },
      { "id" => 103, "name" => "Student Hub" },
      { "id" => 104, "name" => "Homeroom" },
      { "id" => 105, "name" => "", "access_restricted_by_date" => true },
      { "id" => 106, "name" => "Old 2024 Math", "term" => { "end_at" => "2025-05-30T00:00:00Z" } }
    ]
  end

  before do
    allow(client).to receive_messages(
      observees: observees,
      student_courses: courses
    )
    allow(client).to receive(:course_tabs).with(101).and_return([{ "id" => "grades", "hidden" => false }])
    allow(client).to receive(:course_tabs).with(102).and_return([{ "id" => "grades" }])
    allow(client).to receive(:course_tabs).with(103).and_return([{ "id" => "grades", "hidden" => true }])

    allow(client).to receive(:course_grading_periods).with(101).and_return(
      [
        {
          "id" => 1,
          "title" => "Quarter 1",
          "start_date" => "2026-08-15T00:00:00Z",
          "end_date" => "2026-10-15T23:59:59Z",
          "is_closed" => true
        },
        {
          "id" => 2,
          "title" => "Quarter 2",
          "start_date" => "2026-10-16T00:00:00Z",
          "end_date" => "2027-01-15T23:59:59Z",
          "is_closed" => false
        }
      ]
    )
    allow(client).to receive(:course_grading_periods).with(102).and_return([])

    allow(client).to receive(:student_submissions)
      .with(101, student_id: 777, grading_period_id: 2)
      .and_return(
        [
          {
            "score" => 0.0,
            "missing" => true,
            "late" => false,
            "excused" => false,
            "submitted_at" => nil,
            "workflow_state" => "unsubmitted",
            "assignment" => {
              "id" => 1001,
              "name" => "Worksheet 5",
              "points_possible" => 10.0,
              "due_at" => "2026-12-20T05:59:00Z",
              "html_url" => "https://school.instructure.com/courses/101/assignments/1001",
              "published" => true
            }
          },
          {
            "score" => 1.0,
            "missing" => false,
            "late" => true,
            "excused" => false,
            "submitted_at" => "2026-12-22T15:00:00Z",
            "workflow_state" => "graded",
            "assignment" => {
              "id" => 1002,
              "name" => "Quiz 3",
              "points_possible" => 20.0,
              "due_at" => "2026-12-21T05:59:00Z",
              "html_url" => "https://school.instructure.com/courses/101/assignments/1002",
              "published" => true
            }
          },
          {
            "score" => nil,
            "missing" => true,
            "late" => false,
            "excused" => false,
            "submitted_at" => nil,
            "workflow_state" => "unsubmitted",
            "assignment" => {
              "id" => 1003,
              "name" => "Ungraded Missing Homework",
              "points_possible" => 15.0,
              "due_at" => "2026-12-23T05:59:00Z",
              "html_url" => "https://school.instructure.com/courses/101/assignments/1003",
              "published" => true
            }
          },
          {
            "score" => 0.0,
            "missing" => true,
            "excused" => true,
            "workflow_state" => "graded",
            "assignment" => {
              "id" => 1004,
              "name" => "Excused Absence Lab",
              "points_possible" => 10.0,
              "published" => true
            }
          },
          {
            "score" => 0.0,
            "missing" => false,
            "excused" => false,
            "workflow_state" => "graded",
            "assignment" => {
              "id" => 1005,
              "name" => "Zero Point Info",
              "points_possible" => 0.0,
              "published" => true
            }
          },
          {
            "score" => 0.0,
            "missing" => false,
            "excused" => false,
            "graded_at" => "2026-08-28T14:42:32Z",
            "workflow_state" => "graded",
            "assignment" => {
              "id" => 1007,
              "name" => "Undated Q1 Leak",
              "points_possible" => 10.0,
              "due_at" => nil,
              "created_at" => "2026-08-28T14:02:34Z",
              "published" => true
            }
          },
          {
            "score" => 0.0,
            "missing" => true,
            "excused" => false,
            "workflow_state" => "unsubmitted",
            "assignment" => {
              "id" => 1008,
              "name" => "Q1 Assignment Leaked Into Q2",
              "points_possible" => 10.0,
              "due_at" => "2026-10-07T15:10:00Z",
              "published" => true
            }
          },
          {
            "score" => 9.5,
            "missing" => false,
            "excused" => false,
            "workflow_state" => "graded",
            "assignment" => {
              "id" => 1006,
              "name" => "Good Score",
              "points_possible" => 10.0,
              "published" => true
            }
          }
        ]
      )

    allow(client).to receive(:student_submissions)
      .with(102, student_id: 777, grading_period_id: nil)
      .and_return(
        [
          {
            "score" => 18.0,
            "missing" => false,
            "excused" => false,
            "workflow_state" => "graded",
            "assignment" => {
              "id" => 2001,
              "name" => "Cell Lab",
              "points_possible" => 20.0,
              "published" => true
            }
          }
        ]
      )
  end

  describe "#audit_all" do
    it "flags target scores and ungraded missing items in expected order" do
      report = auditor.audit_all.first
      expect(report.student_name).to eq("Alex Student")
      expect(report.all_clear?).to be(false)
      expect(report.flagged_assignments.map(&:assignment_name)).to eq(
        ["Ungraded Missing Homework", "Quiz 3", "Worksheet 5"]
      )

      ungraded, quiz, worksheet = report.flagged_assignments
      expect([ungraded.formatted_score, ungraded.status_text]).to eq(["— / 15", "Missing, Not submitted"])
      expect([quiz.formatted_score, quiz.status_text]).to eq(["1 / 20", "Late"])
      expect(worksheet.formatted_score).to eq("0 / 10")
      expect(worksheet.gradebook_url).to eq("https://school.instructure.com/courses/101/grades/777")
    end

    it "separates clean, grades-disabled, and excluded courses" do
      report = auditor.audit_all.first
      expect(report.clean_courses.map(&:name)).to eq(["Biology"])
      expect(report.disabled_courses.map(&:name)).to eq(["Student Hub"])
      expect(report.disabled_courses.first.reason).to eq("Grades tab is hidden")
      expect(report.excluded_courses.map(&:name)).to eq(["Homeroom"])
    end

    def default_term_submissions
      [
        {
          "score" => 0.0, "missing" => true, "excused" => false, "workflow_state" => "unsubmitted",
          "assignment" => { "id" => 2002, "name" => "2024 Old Missing Work", "points_possible" => 10.0,
                            "due_at" => "2024-02-29T21:30:00Z", "published" => true }
        },
        {
          "score" => 0.0, "missing" => true, "excused" => false, "workflow_state" => "unsubmitted",
          "assignment" => { "id" => 2003, "name" => "Current Period Missing Lab", "points_possible" => 10.0,
                            "due_at" => "2026-11-10T05:59:00Z", "published" => true }
        }
      ]
    end

    it "filters prior-year Default Term assignments when grading_period_starts is configured" do
      dated_config = CanvasGradebookReport::Config.new(
        {
          "canvas" => { "url" => "https://school.instructure.com", "exclude_courses" => ["Homeroom"],
                        "grading_period_starts" => %w[2026-08-12 2026-10-14 2027-01-06] },
          "email" => { "default_recipients" => ["parent@example.com"] },
          "students" => [{ "name" => "Alex Student" }]
        },
        env: {}
      )
      allow(client).to receive(:student_submissions)
        .with(102, student_id: 777, grading_period_id: nil).and_return(default_term_submissions)

      report = described_class.new(client: client, config: dated_config, now: -> { fixed_now }).audit_all.first
      bio_flagged = report.flagged_assignments.select { |item| item.course_id == 102 }.map(&:assignment_name)
      expect(bio_flagged).to eq(["Current Period Missing Lab"])
      expect(report.grading_period_since.strftime("%Y-%m-%d")).to eq("2026-10-14")
    end

    it "raises CanvasError listing available observees when configured student is not found" do
      allow(client).to receive(:observees).and_return([{ "id" => 999, "name" => "Other Kid" }])

      expect { auditor.audit_all }
        .to raise_error(CanvasGradebookReport::CanvasError, /Other Kid \(id: 999\)/)
    end
  end

  describe "#inspect_account" do
    it "returns observee course inspections with grading period and Grades tab info" do
      info = auditor.inspect_account
      inspection = info[:inspections].first

      expect(inspection.student_name).to eq("Alex Student")
      algebra = inspection.courses.find { |c| c.id == 101 }
      hub = inspection.courses.find { |c| c.id == 103 }
      homeroom = inspection.courses.find { |c| c.id == 104 }

      expect(algebra.grades_enabled).to be(true)
      expect(algebra.active_grading_period).to eq("Quarter 2")
      expect(hub.grades_enabled).to be(false)
      expect(homeroom.excluded).to be(true)
    end
  end
end
