# frozen_string_literal: true

require "cgi"
require "json"
require "logger"
require "net/http"
require "openssl"
require "uri"

module CanvasGradebookReport
  class CanvasClient
    JSON_HIJACK_PREFIX = /\Awhile\(1\);\s*/
    MAX_REDIRECTS = 6
    MAX_PAGES = 50
    OPEN_TIMEOUT = 15
    READ_TIMEOUT = 30
    USER_AGENT = "canvas-gradebook-report/1.0 (Ruby Net::HTTP)"

    TRANSIENT_ERRORS = [
      Net::OpenTimeout,
      Net::ReadTimeout,
      Errno::ECONNRESET,
      Errno::ECONNREFUSED,
      Errno::EHOSTUNREACH,
      Errno::ETIMEDOUT,
      EOFError,
      SocketError,
      OpenSSL::SSL::SSLError
    ].freeze

    attr_reader :base_url

    def initialize(base_url:, username:, password:, max_retries: 3, base_backoff: 1.0,
                   sleeper: ->(sec) { sleep(sec) }, logger: Logger.new($stderr, level: Logger::WARN))
      @base_url = base_url.sub(%r{/+\z}, "")
      @username = username
      @password = password
      @max_retries = max_retries
      @base_backoff = base_backoff
      @sleeper = sleeper
      @logger = logger
      @cookies = CookieJar.new
      @authenticated = false
    end

    def login!
      @cookies.clear
      @authenticated = false

      login_uri = URI.parse("#{@base_url}/login/canvas")
      response, final_uri = request_with_redirects(:get, login_uri)
      unless response.is_a?(Net::HTTPSuccess)
        raise CanvasAuthError, "Unable to load Canvas login page (#{final_uri}): HTTP #{response.code}"
      end

      csrf_token = extract_csrf_token(response.body.to_s) || extract_csrf_cookie(final_uri)
      unless csrf_token
        raise CanvasAuthError,
              "Could not find Canvas CSRF token on #{final_uri}. " \
              "Your district may redirect to SSO or present a CAPTCHA."
      end

      post_uri = extract_form_action(response.body.to_s, final_uri)
      post_response, landed_uri = request_with_redirects(
        :post,
        post_uri,
        body: URI.encode_www_form(login_form_data(csrf_token)),
        headers: login_post_headers(final_uri, csrf_token)
      )
      validate_login_outcome!(post_response, landed_uri)

      user = current_user
      @authenticated = true
      user
    end

    def authenticated?
      @authenticated
    end

    def current_user
      get_json("/api/v1/users/self")
    end

    def observees
      get_paginated("/api/v1/users/self/observees", per_page: 100)
    end

    def student_courses(student_id)
      get_paginated(
        "/api/v1/users/#{student_id}/courses",
        enrollment_state: "active",
        "include[]" => "term",
        per_page: 100
      )
    end

    def course_tabs(course_id)
      get_paginated("/api/v1/courses/#{course_id}/tabs", per_page: 100)
    end

    def course_grading_periods(course_id)
      data = get_json("/api/v1/courses/#{course_id}/grading_periods")
      return data["grading_periods"] if data.is_a?(Hash) && data["grading_periods"].is_a?(Array)
      return data if data.is_a?(Array)

      []
    rescue CanvasApiError => e
      return [] if [403, 404].include?(e.status)

      raise
    end

    def student_submissions(course_id, student_id:, grading_period_id: nil)
      params = {
        "student_ids[]" => student_id,
        "include[]" => "assignment",
        per_page: 100
      }
      params[:grading_period_id] = grading_period_id if grading_period_id
      get_paginated("/api/v1/courses/#{course_id}/students/submissions", params)
    end

    def get_json(path_or_url, params = {})
      uri = build_uri(path_or_url, params)
      response = execute_with_retries(:get, uri, headers: api_headers)
      parse_api_response(response, uri)
    end

    def get_paginated(path_or_url, params = {})
      results = []
      next_url = build_uri(path_or_url, params)
      pages = 0

      while next_url
        pages += 1
        if pages > MAX_PAGES
          raise CanvasApiError,
                "Exceeded maximum pagination limit (#{MAX_PAGES} pages) at #{next_url}"
        end

        response = execute_with_retries(:get, next_url, headers: api_headers)
        parsed = parse_api_response(response, next_url)
        results.concat(parsed.is_a?(Array) ? parsed : [parsed])
        next_url = extract_next_link(response["link"])
      end

      results
    end

    private

    def api_headers
      {
        "Accept" => "application/json",
        "X-Requested-With" => "XMLHttpRequest"
      }
    end

    def validate_login_outcome!(response, landed_uri)
      if landed_uri.path.to_s.include?("/login/")
        raise CanvasAuthError,
              "Canvas login was rejected and redirected back to #{landed_uri}. " \
              "Verify CANVAS_USERNAME and CANVAS_PASSWORD."
      end

      return if response.is_a?(Net::HTTPSuccess)

      raise CanvasAuthError, "Canvas login returned unexpected HTTP #{response.code} at #{landed_uri}"
    end

    def parse_api_response(response, uri)
      code = response.code.to_i
      body = response.body.to_s

      case code
      when 200..299
        cleaned = body.sub(JSON_HIJACK_PREFIX, "")
        JSON.parse(cleaned)
      when 401
        raise CanvasAuthError, "Canvas API returned HTTP 401 Unauthorized for #{uri}"
      when 403
        raise CanvasForbiddenError.new("Canvas API returned HTTP 403 Forbidden for #{uri}", status: 403, body: body)
      when 300..399
        location = response["location"].to_s
        if location.include?("/login")
          raise CanvasAuthError, "Canvas session expired or unauthorized (redirected to #{location})"
        end

        raise CanvasApiError.new("Unexpected HTTP #{code} redirect to #{location} for #{uri}", status: code, body: body)
      else
        raise CanvasApiError.new("Canvas API error HTTP #{code} for #{uri}", status: code, body: body)
      end
    rescue JSON::ParserError => e
      raise CanvasApiError.new("Invalid JSON from Canvas API at #{uri}: #{e.message}", status: code, body: body)
    end

    def request_with_redirects(method, uri, body: nil, headers: {})
      current_method = method
      current_uri = uri
      current_body = body
      current_headers = headers.dup

      (MAX_REDIRECTS + 1).times do
        response = execute_with_retries(current_method, current_uri, body: current_body, headers: current_headers)
        return [response, current_uri] unless response.is_a?(Net::HTTPRedirection)

        location = response["location"]
        return [response, current_uri] unless location

        current_uri = URI.join(current_uri.to_s, location)
        next unless %w[301 302 303].include?(response.code)

        current_method = :get
        current_body = nil
        current_headers.delete("Content-Type")
      end

      raise CanvasApiError, "Too many redirects (more than #{MAX_REDIRECTS}) while requesting #{uri}"
    end

    def execute_with_retries(method, uri, body: nil, headers: {})
      attempt = 0

      loop do
        attempt += 1
        response = perform_http(method, uri, body: body, headers: headers)
        @cookies.store_from_response(response, uri)

        code = response.code.to_i
        return response unless retryable_status?(code) && attempt <= @max_retries

        delay = retry_delay(attempt, response["retry-after"])
        @logger.warn("Canvas HTTP #{code} on #{uri}; retrying in #{delay}s (attempt #{attempt}/#{@max_retries})")
        @sleeper.call(delay)
      rescue *TRANSIENT_ERRORS => e
        if attempt > @max_retries
          raise CanvasApiError,
                "Network error contacting Canvas (#{uri}): #{e.class}: #{e.message}"
        end

        delay = retry_delay(attempt, nil)
        @logger.warn(
          "Canvas transient error #{e.class} on #{uri}; retrying in #{delay}s (attempt #{attempt}/#{@max_retries})"
        )
        @sleeper.call(delay)
      end
    end

    def perform_http(method, uri, body: nil, headers: {})
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = OPEN_TIMEOUT
      http.read_timeout = READ_TIMEOUT

      request = build_request(method, uri, body: body, headers: headers)
      http.request(request)
    end

    def build_request(method, uri, body:, headers:)
      klass = method == :post ? Net::HTTP::Post : Net::HTTP::Get
      request = klass.new(uri.request_uri)
      request["User-Agent"] = USER_AGENT
      headers.each { |k, v| request[k] = v }

      cookie_str = @cookies.cookie_header(uri)
      request["Cookie"] = cookie_str if cookie_str
      request.body = body if body
      request
    end

    def retryable_status?(code)
      code == 429 || (500..599).cover?(code)
    end

    def retry_delay(attempt, retry_after_header)
      return [Integer(retry_after_header).to_f, 30.0].min if retry_after_header&.match?(/\A\d+\z/)

      @base_backoff * (2**(attempt - 1))
    end

    def login_form_data(csrf_token)
      {
        "utf8" => "\u2713",
        "authenticity_token" => csrf_token,
        "redirect_to_ssl" => "1",
        "pseudonym_session[unique_id]" => @username,
        "pseudonym_session[password]" => @password,
        "pseudonym_session[remember_me]" => "0"
      }
    end

    def login_post_headers(final_uri, csrf_token)
      {
        "Content-Type" => "application/x-www-form-urlencoded",
        "Referer" => final_uri.to_s,
        "Origin" => "#{final_uri.scheme}://#{final_uri.host}",
        "X-CSRF-Token" => csrf_token
      }
    end

    def extract_csrf_cookie(uri)
      raw = @cookies.cookie_value("_csrf_token", uri)
      return nil if raw.nil? || raw.empty?

      CGI.unescape(raw)
    end

    def build_uri(path_or_url, params)
      uri = if path_or_url.is_a?(URI)
              path_or_url.dup
            elsif path_or_url.to_s.start_with?("http://", "https://")
              URI.parse(path_or_url.to_s)
            else
              URI.parse("#{@base_url}#{path_or_url}")
            end

      return uri if params.nil? || params.empty?

      existing = URI.decode_www_form(uri.query.to_s)
      params.each do |k, v|
        Array(v).each { |item| existing << [k.to_s, item.to_s] }
      end
      uri.query = URI.encode_www_form(existing)
      uri
    end

    def extract_next_link(link_header)
      return nil if link_header.nil? || link_header.empty?

      link_header.split(",").each do |part|
        match = part.match(/<([^>]+)>\s*;\s*rel="next"/)
        return URI.parse(match[1]) if match
      end
      nil
    end

    def extract_csrf_token(html)
      input_match = html.match(/<input[^>]*name=["']authenticity_token["'][^>]*value=["']([^"']+)["'][^>]*>/i) ||
                    html.match(/<input[^>]*value=["']([^"']+)["'][^>]*name=["']authenticity_token["'][^>]*>/i)
      return CGI.unescapeHTML(input_match[1]) if input_match

      meta_match = html.match(/<meta[^>]*name=["']csrf-token["'][^>]*content=["']([^"']+)["'][^>]*>/i) ||
                   html.match(/<meta[^>]*content=["']([^"']+)["'][^>]*name=["']csrf-token["'][^>]*>/i)
      return CGI.unescapeHTML(meta_match[1]) if meta_match

      nil
    end

    def extract_form_action(html, current_uri)
      form_match = html.match(/<form[^>]*id=["']login_form["'][^>]*action=["']([^"']+)["']/i) ||
                   html.match(%r{<form[^>]*action=["']([^"']*/login/canvas[^"']*)["']}i)
      return current_uri unless form_match

      URI.join(current_uri.to_s, CGI.unescapeHTML(form_match[1]))
    end
  end
end
