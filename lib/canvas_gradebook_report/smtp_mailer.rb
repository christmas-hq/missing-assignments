# frozen_string_literal: true

require "logger"
require "mail"
require "net/smtp"
require "openssl"

module CanvasGradebookReport
  class SmtpMailer
    DEFAULT_HOST = "smtp.gmail.com"
    DEFAULT_PORT = 587
    OPEN_TIMEOUT = 15
    READ_TIMEOUT = 30

    TRANSIENT_ERRORS = [
      Net::SMTPServerBusy,
      Net::SMTPUnknownError,
      Net::OpenTimeout,
      Net::ReadTimeout,
      Errno::ECONNRESET,
      Errno::ECONNREFUSED,
      Errno::ETIMEDOUT,
      EOFError,
      SocketError,
      OpenSSL::SSL::SSLError
    ].freeze

    def initialize(username:, password:, from: nil, host: DEFAULT_HOST, port: DEFAULT_PORT,
                   max_retries: 3, base_backoff: 1.0, sleeper: ->(sec) { sleep(sec) },
                   logger: Logger.new($stderr, level: Logger::WARN), smtp_factory: nil)
      @username = username
      @password = password
      @from = from && !from.empty? ? from : username
      @host = host
      @port = port
      @max_retries = max_retries
      @base_backoff = base_backoff
      @sleeper = sleeper
      @logger = logger
      @smtp_factory = smtp_factory || ->(h, p) { Net::SMTP.new(h, p) }
    end

    def send_email(to:, subject:, html_body:, text_body:)
      recipients = Array(to).compact.reject(&:empty?)
      raise GmailError, "Cannot send email without recipients" if recipients.empty?

      raw_message = build_rfc2822_message(to: recipients, subject: subject, html_body: html_body, text_body: text_body)

      with_retries do
        open_smtp do |smtp|
          smtp.send_message(raw_message, @username, recipients)
        end
      end
    rescue Net::SMTPAuthenticationError => e
      raise GmailAuthError,
            "Gmail SMTP authentication failed (#{e.message.strip}). " \
            "Verify GMAIL_USERNAME and GMAIL_APP_PASSWORD (requires a 16-char Google App Password with 2FA enabled)."
    rescue Net::SMTPError => e
      raise GmailError, "Gmail SMTP send failed: #{e.class}: #{e.message.strip}"
    end

    def verify_connection!
      open_smtp { |_smtp| true }
      { ok: true, detail: "Authenticated to #{@host}:#{@port} as #{@username}" }
    rescue Net::SMTPAuthenticationError => e
      {
        ok: false,
        detail: "Authentication failed (#{e.message.strip}) — verify GMAIL_USERNAME and GMAIL_APP_PASSWORD"
      }
    rescue *TRANSIENT_ERRORS, Net::SMTPError => e
      { ok: false, detail: "SMTP connection failed (#{e.class}: #{e.message.strip})" }
    end

    def build_rfc2822_message(to:, subject:, html_body:, text_body:)
      mail = Mail.new
      mail.to = to
      mail.from = @from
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

    def open_smtp(&)
      smtp = @smtp_factory.call(@host, @port)
      smtp.open_timeout = OPEN_TIMEOUT
      smtp.read_timeout = READ_TIMEOUT
      smtp.enable_starttls_auto
      helo_domain = @username.to_s.split("@", 2)[1] || "localhost"
      smtp.start(helo_domain, @username, @password, :plain, &)
    end

    def with_retries
      attempt = 0

      loop do
        attempt += 1
        return yield
      rescue *TRANSIENT_ERRORS => e
        if attempt > @max_retries
          raise GmailError, "Gmail SMTP transient failure after #{@max_retries} retries: #{e.class}: #{e.message}"
        end

        delay = @base_backoff * (2**(attempt - 1))
        @logger.warn("Gmail SMTP error (#{e.class}); retrying in #{delay}s (attempt #{attempt}/#{@max_retries})")
        @sleeper.call(delay)
      end
    end
  end
end
