# frozen_string_literal: true

require "spec_helper"
require "net/http"
require "uri"

RSpec.describe CanvasGradebookReport::CookieJar do
  subject(:jar) { described_class.new }

  let(:base_uri) { URI.parse("https://school.instructure.com/login/canvas") }

  def build_response(set_cookies)
    res = Net::HTTPOK.new("1.1", "200", "OK")
    set_cookies.each { |c| res.add_field("set-cookie", c) }
    res
  end

  it "stores and returns matching cookies across paths and subdomains" do
    res = build_response([
                           "canvas_session=abc123; Path=/; Secure; HttpOnly",
                           "_csrf_token=tok456; Domain=.instructure.com; Path=/; Expires=Wed, 21 Oct 2037 07:28:00 GMT"
                         ])
    jar.store_from_response(res, base_uri)

    api_uri = URI.parse("https://school.instructure.com/api/v1/users/self")
    header = jar.cookie_header(api_uri)
    expect(header).to include("canvas_session=abc123")
    expect(header).to include("_csrf_token=tok456")

    other_sub = URI.parse("https://files.instructure.com/download")
    expect(jar.cookie_header(other_sub)).to eq("_csrf_token=tok456")
    expect(jar.cookie_value("_csrf_token", api_uri)).to eq("tok456")
  end

  it "does not send Secure cookies over plain HTTP" do
    res = build_response(["canvas_session=secret; Path=/; Secure"])
    jar.store_from_response(res, base_uri)

    http_uri = URI.parse("http://school.instructure.com/api/v1/users/self")
    expect(jar.cookie_header(http_uri)).to be_nil
  end

  it "deletes cookies when Max-Age is zero or expired" do
    now = Time.utc(2026, 12, 27, 12, 0, 0)
    jar.store_from_response(build_response(["canvas_session=abc; Path=/; Max-Age=3600"]), base_uri, now: now)
    expect(jar.cookie_header(base_uri, now: now + 60)).to eq("canvas_session=abc")

    jar.store_from_response(build_response(["canvas_session=deleted; Path=/; Max-Age=0"]), base_uri, now: now + 60)
    expect(jar.cookie_header(base_uri, now: now + 60)).to be_nil
  end
end
