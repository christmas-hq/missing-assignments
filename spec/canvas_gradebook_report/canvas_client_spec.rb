# frozen_string_literal: true

require "spec_helper"

RSpec.describe CanvasGradebookReport::CanvasClient do
  let(:base_url) { "https://school.instructure.com" }
  let(:sleeps) { [] }
  let(:client) do
    described_class.new(
      base_url: base_url,
      username: "parent@example.com",
      password: "super-secret",
      max_retries: 2,
      base_backoff: 0.5,
      sleeper: ->(s) { sleeps << s },
      logger: Logger.new(File::NULL)
    )
  end

  let(:login_html) do
    <<~HTML
      <html>
        <body>
          <form id="login_form" action="/login/canvas" method="post">
            <input type="hidden" name="authenticity_token" value="csrf+token&#x2F;123" />
          </form>
        </body>
      </html>
    HTML
  end

  describe "#login!" do
    def stub_successful_login
      stub_request(:get, "#{base_url}/login/canvas").to_return(
        status: 200,
        body: login_html,
        headers: { "Set-Cookie" => "_csrf_token=init; Path=/; Secure" }
      )
      stub_request(:post, "#{base_url}/login/canvas")
        .with(
          body: hash_including(
            "authenticity_token" => "csrf+token/123",
            "pseudonym_session" => hash_including("unique_id" => "parent@example.com", "password" => "super-secret")
          ),
          headers: { "Cookie" => /_csrf_token=init/ }
        )
        .to_return(
          status: 302,
          headers: { "Location" => "#{base_url}/", "Set-Cookie" => "canvas_session=live-session; Path=/; Secure" }
        )
      stub_request(:get, "#{base_url}/").with(headers: { "Cookie" => /canvas_session=live-session/ })
                                        .to_return(status: 200, body: "<html>Dashboard</html>")
      stub_request(:get, "#{base_url}/api/v1/users/self")
        .with(headers: { "Cookie" => /canvas_session=live-session/, "Accept" => "application/json" })
        .to_return(status: 200, body: "while(1);{\"id\":100,\"name\":\"Parent User\"}")
    end

    it "extracts CSRF token, posts credentials, stores session cookies, and strips while(1); prefix" do
      stub_successful_login

      user = client.login!
      expect(user).to eq("id" => 100, "name" => "Parent User")
      expect(client).to be_authenticated
    end

    it "extracts CSRF token from _csrf_token cookie on Canvas React login pages" do
      stub_request(:get, "#{base_url}/login/canvas").to_return(
        status: 200,
        body: '<html><body class="bare-layout"><div id="new_login_data"></div></body></html>',
        headers: { "Set-Cookie" => "_csrf_token=abc%2Fdef%2B123%3D%3D; path=/; secure" }
      )
      stub_request(:post, "#{base_url}/login/canvas")
        .with(
          body: hash_including("authenticity_token" => "abc/def+123=="),
          headers: { "X-CSRF-Token" => "abc/def+123==" }
        )
        .to_return(
          status: 302,
          headers: { "Location" => "#{base_url}/", "Set-Cookie" => "canvas_session=live; Path=/; Secure" }
        )
      stub_request(:get, "#{base_url}/").to_return(status: 200, body: "OK")
      stub_request(:get, "#{base_url}/api/v1/users/self").to_return(status: 200, body: '{"id":100,"name":"Parent"}')

      expect(client.login!).to eq("id" => 100, "name" => "Parent")
    end

    it "raises CanvasAuthError when redirected back to /login/canvas" do
      stub_request(:get, "#{base_url}/login/canvas").to_return(status: 200, body: login_html)
      stub_request(:post, "#{base_url}/login/canvas")
        .to_return(status: 302, headers: { "Location" => "#{base_url}/login/canvas" })

      expect { client.login! }.to raise_error(CanvasGradebookReport::CanvasAuthError, /rejected/)
    end

    it "raises CanvasAuthError when CSRF token is absent (SSO or CAPTCHA)" do
      stub_request(:get, "#{base_url}/login/canvas").to_return(status: 200,
                                                               body: "<html><body>SSO Redirect</body></html>")

      expect { client.login! }.to raise_error(CanvasGradebookReport::CanvasAuthError, /CSRF token/)
    end
  end

  describe "#get_paginated" do
    it "follows Link rel=next headers across multiple pages" do
      page1 = "#{base_url}/api/v1/users/self/observees?per_page=100"
      page2 = "#{base_url}/api/v1/users/self/observees?page=2&per_page=100"

      stub_request(:get, page1).to_return(
        status: 200,
        body: "while(1);[{\"id\":1,\"name\":\"Alex\"}]",
        headers: { "Link" => "<#{page2}>; rel=\"next\", <#{page2}>; rel=\"last\"" }
      )
      stub_request(:get, page2).to_return(
        status: 200,
        body: "while(1);[{\"id\":2,\"name\":\"Sam\"}]"
      )

      expect(client.observees).to eq([{ "id" => 1, "name" => "Alex" }, { "id" => 2, "name" => "Sam" }])
    end
  end

  describe "retry and error handling" do
    it "retries transient 503 and 429 responses with backoff before succeeding" do
      stub_request(:get, "#{base_url}/api/v1/users/self")
        .to_return(status: 503, body: "Unavailable")
        .then.to_return(status: 429, headers: { "Retry-After" => "2" }, body: "Rate limited")
        .then.to_return(status: 200, body: "{\"id\":100}")

      expect(client.current_user).to eq("id" => 100)
      expect(sleeps).to eq([0.5, 2.0])
    end

    it "raises CanvasForbiddenError on HTTP 403" do
      stub_request(:get, "#{base_url}/api/v1/courses/55/tabs?per_page=100")
        .to_return(status: 403, body: "Forbidden")

      expect { client.course_tabs(55) }.to raise_error(CanvasGradebookReport::CanvasForbiddenError)
    end

    it "returns empty array for grading periods when Canvas returns 404" do
      stub_request(:get, "#{base_url}/api/v1/courses/55/grading_periods")
        .to_return(status: 404, body: "Not found")

      expect(client.course_grading_periods(55)).to eq([])
    end
  end
end
