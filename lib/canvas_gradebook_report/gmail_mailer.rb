# frozen_string_literal: true

require "google/apis/gmail_v1"
require "logger"
require "mail"

module CanvasGradebookReport
  class GmailMailer
    TRANSIENT_ERRORS = [
      Google::Apis::ServerError,
      Google::Apis::RateLimitError,
      Google::Apis::TransmissionError,
      Net::OpenTimeout,
      Net::ReadTimeout,
      Errno::ECONNRESET,
      SocketError
    ].freeze

    def initialize(auth:, from: nil, max_retries: 3, base_backoff: 1.0,
                   sleeper: ->(sec) { sleep(sec) }, logger: Logger.new($stderr, level: Logger::WARN),
                   service: nil)
      @auth = auth
      @from = from
      @max_retries = max_retries
      @base_backoff = base_backoff
      @sleeper = sleeper
      @logger = logger
      @service = service
    end

    def send_email(to:, subject:, html_body:, text_body:)
      recipients = Array(to).compact.reject(&:empty?)
      raise GmailError, "Cannot send email without recipients" if recipients.empty?

      raw_message = build_rfc2822_message(to: recipients, subject: subject, html_body: html_body, text_body: text_body)
      message_object = Google::Apis::GmailV1::Message.new(raw: raw_message)

      with_retries do
        service = gmail_service
        service.authorization = @auth.authorization
        service.send_user_message("me", message_object)
      end
    rescue Google::Apis::AuthorizationError, Signet::AuthorizationError => e
      raise GmailAuthError, "Gmail API authorization error: #{e.message}"
    rescue Google::Apis::Error => e
      raise GmailError, "Gmail API send failed: #{e.message}"
    end

    def build_rfc2822_message(to:, subject:, html_body:, text_body:)
      mail = Mail.new
      mail.to = to
      mail.from = @from if @from && !@from.empty?
      mail.subject = subject

      mail.text_part = Mail::Part.new do
        content_type "text/plain; charset=UTF-8"
        body text_body
      end

      mail.html_part = Mail::Part.new do
        content_type "text/html; charset=UTF-8"
        body html_body
      end

      mail.encoded
    end

    private

    def gmail_service
      return @service if @service

      svc = Google::Apis::GmailV1::GmailService.new
      svc.client_options.application_name = "canvas-gradebook-report"
      svc.client_options.open_timeout_sec = 15
      svc.client_options.read_timeout_sec = 30
      svc
    end

    def with_retries
      attempt = 0

      loop do
        attempt += 1
        return yield
      rescue *TRANSIENT_ERRORS => e
        if attempt > @max_retries
          raise GmailError, "Gmail API transient failure after #{@max_retries} retries: #{e.class}: #{e.message}"
        end

        delay = @base_backoff * (2**(attempt - 1))
        @logger.warn("Gmail API error (#{e.class}); retrying in #{delay}s (attempt #{attempt}/#{@max_retries})")
        @sleeper.call(delay)
      end
    end
  end
end
