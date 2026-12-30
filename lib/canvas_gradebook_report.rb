# frozen_string_literal: true

module CanvasGradebookReport
  class Error < StandardError; end
  class ConfigError < Error; end
  class CanvasError < Error; end
  class CanvasAuthError < CanvasError; end

  class CanvasApiError < CanvasError
    attr_reader :status, :body

    def initialize(message, status: nil, body: nil)
      super(message)
      @status = status
      @body = body
    end
  end

  class CanvasForbiddenError < CanvasApiError; end
  class GmailError < Error; end
  class GmailAuthError < GmailError; end
end

require_relative "canvas_gradebook_report/config"
require_relative "canvas_gradebook_report/cookie_jar"
require_relative "canvas_gradebook_report/canvas_client"
require_relative "canvas_gradebook_report/models"
require_relative "canvas_gradebook_report/grading_period_filter"
require_relative "canvas_gradebook_report/auditor"
require_relative "canvas_gradebook_report/report_renderer"
require_relative "canvas_gradebook_report/gmail_auth"
require_relative "canvas_gradebook_report/gmail_mailer"
require_relative "canvas_gradebook_report/runner"
require_relative "canvas_gradebook_report/cli"
