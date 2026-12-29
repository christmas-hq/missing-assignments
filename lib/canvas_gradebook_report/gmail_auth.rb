# frozen_string_literal: true

require "fileutils"
require "googleauth"
require "json"
require "securerandom"
require "socket"
require "time"
require "uri"

module CanvasGradebookReport
  class GmailAuth
    SCOPE = "https://www.googleapis.com/auth/gmail.send"
    AUTH_URI = "https://accounts.google.com/o/oauth2/v2/auth"
    TOKEN_URI = "https://oauth2.googleapis.com/token"
    EXPIRY_BUFFER_SECONDS = 60

    attr_reader :token_path

    def initialize(client_id:, client_secret:, token_path:, now: -> { Time.now })
      @client_id = client_id
      @client_secret = client_secret
      @token_path = token_path
      @now = now
    end

    def authorization
      data = read_token_file
      creds = build_credentials(data)
      refresh_credentials!(creds, data) if needs_refresh?(creds)
      creds
    end

    def token_status
      unless File.exist?(@token_path)
        return { ok: false, detail: "Token file not found at #{@token_path} (run auth-gmail)" }
      end

      creds = authorization
      expires = creds.expires_at ? creds.expires_at.utc.iso8601 : "unknown"
      { ok: true, detail: "Valid refresh token loaded from #{@token_path} (access token expires #{expires})" }
    rescue GmailAuthError => e
      { ok: false, detail: e.message }
    end

    def authorize_interactive!(port: 8080, manual: false, input: $stdin, output: $stdout)
      state = SecureRandom.hex(16)
      redirect_uri = "http://127.0.0.1:#{port}/callback"
      url = authorization_url(redirect_uri: redirect_uri, state: state)

      output.puts "Open this URL in your browser to authorize Gmail send-only access:"
      output.puts ""
      output.puts "  #{url}"
      output.puts ""

      code = if manual
               capture_code_manually(state: state, input: input, output: output)
             else
               output.puts "Waiting for OAuth callback on http://127.0.0.1:#{port}/callback ..."
               capture_code_via_loopback(port: port, expected_state: state)
             end

      creds = exchange_code(code: code, redirect_uri: redirect_uri)
      save_token_file(creds)
      output.puts "Gmail OAuth token saved to #{@token_path}."
      creds
    end

    def authorization_url(redirect_uri:, state:)
      params = {
        client_id: @client_id,
        redirect_uri: redirect_uri,
        response_type: "code",
        scope: SCOPE,
        access_type: "offline",
        prompt: "consent",
        state: state
      }
      "#{AUTH_URI}?#{URI.encode_www_form(params)}"
    end

    def parse_callback_url(raw_url, expected_state:)
      uri = URI.parse(raw_url.to_s.strip)
      params = URI.decode_www_form(uri.query.to_s).to_h

      raise GmailAuthError, "Google OAuth returned error: #{params["error"]}" if params["error"]

      if expected_state && params["state"] != expected_state
        raise GmailAuthError, "OAuth state mismatch — aborting for security"
      end

      code = params["code"]
      raise GmailAuthError, "Authorization code missing from redirect URL" if code.nil? || code.empty?

      code
    rescue URI::InvalidURIError => e
      raise GmailAuthError, "Invalid redirect URL: #{e.message}"
    end

    private

    def read_token_file
      unless File.exist?(@token_path)
        raise GmailAuthError,
              "Gmail OAuth token file not found at #{@token_path}. Run `bin/canvas-report auth-gmail` first."
      end

      data = JSON.parse(File.read(@token_path))
      unless data.is_a?(Hash) && !data["refresh_token"].to_s.strip.empty?
        raise GmailAuthError,
              "Gmail OAuth token file at #{@token_path} is missing a refresh_token. Re-run `auth-gmail`."
      end

      data
    rescue JSON::ParserError => e
      raise GmailAuthError, "Corrupt Gmail token JSON at #{@token_path}: #{e.message}"
    end

    def build_credentials(data)
      expires_at = data["expires_at"] ? Time.parse(data["expires_at"].to_s) : nil
      Google::Auth::UserRefreshCredentials.new(
        client_id: @client_id,
        client_secret: @client_secret,
        scope: [SCOPE],
        refresh_token: data["refresh_token"],
        access_token: data["access_token"],
        expires_at: expires_at
      )
    rescue ArgumentError
      Google::Auth::UserRefreshCredentials.new(
        client_id: @client_id,
        client_secret: @client_secret,
        scope: [SCOPE],
        refresh_token: data["refresh_token"]
      )
    end

    def needs_refresh?(creds)
      return true if creds.access_token.nil? || creds.access_token.empty?
      return true if creds.expires_at.nil?

      creds.expires_at <= (@now.call + EXPIRY_BUFFER_SECONDS)
    end

    def refresh_credentials!(creds, existing_data)
      creds.fetch_access_token!
      save_token_file(creds, fallback_refresh_token: existing_data["refresh_token"])
    rescue Signet::AuthorizationError => e
      raise GmailAuthError,
            "Gmail OAuth refresh failed (#{e.message}). Re-run `auth-gmail`. " \
            "Tip: publish your Google Cloud OAuth app to Production to avoid 7-day Testing token expiry."
    end

    def exchange_code(code:, redirect_uri:)
      creds = Google::Auth::UserRefreshCredentials.new(
        client_id: @client_id,
        client_secret: @client_secret,
        scope: [SCOPE],
        redirect_uri: redirect_uri
      )
      creds.code = code
      creds.fetch_access_token!
      unless creds.refresh_token && !creds.refresh_token.empty?
        raise GmailAuthError,
              "Google did not return a refresh_token. Revoke previous app access in your Google Account " \
              "security settings and re-run `auth-gmail`."
      end
      creds
    rescue Signet::AuthorizationError => e
      raise GmailAuthError, "Failed to exchange Gmail authorization code: #{e.message}"
    end

    def capture_code_manually(state:, input:, output:)
      output.puts "After authorizing, your browser will redirect to http://127.0.0.1:.../callback?..."
      output.puts "Even if the page fails to load, copy the full URL from your browser address bar and paste it below:"
      output.print "Redirect URL: "
      output.flush
      pasted = input.gets
      raise GmailAuthError, "No redirect URL provided" if pasted.nil? || pasted.strip.empty?

      parse_callback_url(pasted, expected_state: state)
    end

    def capture_code_via_loopback(port:, expected_state:)
      server = TCPServer.new("0.0.0.0", port)
      begin
        socket = server.accept
        request_line = socket.gets.to_s
        path = request_line.split[1].to_s
        full_url = "http://127.0.0.1:#{port}#{path}"

        begin
          code = parse_callback_url(full_url, expected_state: expected_state)
          write_http_response(socket, 200, "Gmail authorization complete. You may close this browser tab.")
          code
        rescue GmailAuthError => e
          write_http_response(socket, 400, "Authorization failed: #{e.message}")
          raise
        ensure
          socket.close unless socket.closed?
        end
      ensure
        server.close unless server.closed?
      end
    end

    def write_http_response(socket, status_code, message)
      body = "<!DOCTYPE html><html><body style='font-family:sans-serif;padding:24px;'><h2>#{message}</h2></body></html>"
      status_text = status_code == 200 ? "OK" : "Bad Request"
      socket.write(
        "HTTP/1.1 #{status_code} #{status_text}\r\n" \
        "Content-Type: text/html; charset=utf-8\r\n" \
        "Content-Length: #{body.bytesize}\r\n" \
        "Connection: close\r\n\r\n" \
        "#{body}"
      )
    end

    def save_token_file(creds, fallback_refresh_token: nil)
      FileUtils.mkdir_p(File.dirname(@token_path))

      payload = {
        "client_id" => @client_id,
        "access_token" => creds.access_token,
        "refresh_token" => creds.refresh_token || fallback_refresh_token,
        "scope" => SCOPE,
        "expires_at" => creds.expires_at&.utc&.iso8601,
        "updated_at" => @now.call.utc.iso8601
      }

      tmp_path = "#{@token_path}.tmp.#{Process.pid}"
      File.write(tmp_path, "#{JSON.pretty_generate(payload)}\n")
      File.chmod(0o600, tmp_path)
      File.rename(tmp_path, @token_path)
    rescue SystemCallError => e
      raise GmailAuthError, "Unable to write Gmail token file #{@token_path}: #{e.message}"
    end
  end
end
