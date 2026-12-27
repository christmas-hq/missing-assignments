# frozen_string_literal: true

require "time"

module CanvasGradebookReport
  class CookieJar
    Cookie = Struct.new(:name, :value, :domain, :host_only, :path, :expires_at, :secure, keyword_init: true) do
      def expired?(now = Time.now)
        !expires_at.nil? && expires_at <= now
      end
    end

    def initialize
      @cookies = {}
    end

    def store_from_response(response, uri, now: Time.now)
      headers = response.get_fields("set-cookie")
      return if headers.nil? || headers.empty?

      headers.each do |raw|
        cookie = parse_cookie(raw, uri, now)
        next unless cookie

        key = [cookie.domain, cookie.path, cookie.name]
        if cookie.expired?(now)
          @cookies.delete(key)
        else
          @cookies[key] = cookie
        end
      end
    end

    def cookie_header(uri, now: Time.now)
      matching = matching_cookies(uri, now: now)
      return nil if matching.empty?

      matching.map { |c| "#{c.name}=#{c.value}" }.join("; ")
    end

    def cookie_value(name, uri, now: Time.now)
      matching_cookies(uri, now: now).find { |c| c.name == name }&.value
    end

    def empty?
      @cookies.empty?
    end

    def clear
      @cookies.clear
    end

    private

    def matching_cookies(uri, now: Time.now)
      prune_expired!(now)
      @cookies.values.select { |c| matches_uri?(c, uri) }.sort_by { |c| -c.path.length }
    end

    def parse_cookie(raw, uri, now)
      parts = raw.split(";").map(&:strip)
      name_value = parts.shift
      return nil if name_value.nil? || !name_value.include?("=")

      name, value = name_value.split("=", 2)
      name = name.strip
      return nil if name.empty?

      attrs = parse_attributes(parts)
      domain, host_only = resolve_domain(attrs["domain"], uri.host)
      return nil unless domain

      path = attrs["path"]&.start_with?("/") ? attrs["path"] : default_path(uri.path)
      expires_at = resolve_expiry(attrs, now)

      Cookie.new(
        name: name,
        value: value.to_s,
        domain: domain,
        host_only: host_only,
        path: path,
        expires_at: expires_at,
        secure: attrs.key?("secure")
      )
    end

    def parse_attributes(parts)
      parts.each_with_object({}) do |part, hash|
        next if part.empty?

        k, v = part.split("=", 2)
        hash[k.strip.downcase] = v&.strip
      end
    end

    def resolve_domain(domain_attr, request_host)
      host = request_host.to_s.downcase
      return [host, true] if domain_attr.nil? || domain_attr.empty?

      candidate = domain_attr.downcase.sub(/\A\./, "")
      return nil unless host == candidate || host.end_with?(".#{candidate}")

      [candidate, false]
    end

    def default_path(request_path)
      return "/" if request_path.nil? || request_path.empty? || !request_path.start_with?("/")

      idx = request_path.rindex("/")
      idx.nil? || idx.zero? ? "/" : request_path[0...idx]
    end

    def resolve_expiry(attrs, now)
      return now + Integer(attrs["max-age"]) if attrs["max-age"]&.match?(/\A-?\d+\z/)

      return nil unless attrs["expires"]

      Time.httpdate(attrs["expires"])
    rescue ArgumentError
      begin
        Time.parse(attrs["expires"])
      rescue ArgumentError
        nil
      end
    end

    def matches_uri?(cookie, uri)
      return false if cookie.secure && uri.scheme != "https"

      host = uri.host.to_s.downcase
      domain_match = if cookie.host_only
                       host == cookie.domain
                     else
                       host == cookie.domain || host.end_with?(".#{cookie.domain}")
                     end
      return false unless domain_match

      req_path = uri.path.nil? || uri.path.empty? ? "/" : uri.path
      path_match?(cookie.path, req_path)
    end

    def path_match?(cookie_path, req_path)
      return true if req_path == cookie_path
      return req_path.start_with?(cookie_path) if cookie_path.end_with?("/")

      req_path.start_with?("#{cookie_path}/")
    end

    def prune_expired!(now)
      @cookies.delete_if { |_k, c| c.expired?(now) }
    end
  end
end
