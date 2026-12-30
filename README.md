# Canvas Gradebook Report (`missing-assignments`)

A lightweight, Dockerized Ruby program for NAS deployment (e.g., UGREEN DXP2800 / UGOS Pro, `linux/amd64`) that logs into a district Canvas parent/observer portal (no Canvas API token required), audits active-grading-period course gradebooks for missing or low-score assignments, and emails clean HTML + plain-text reports via the Gmail OAuth2 API on a schedule.

## Features

- **No Canvas API Token Required**: Authenticates via Canvas's `/login/canvas` web session form using pure Ruby `Net::HTTP` + cookies, then queries Canvas's `/api/v1` JSON endpoints directly (handling Canvas's `while(1);` cookie-auth prefix and `Link`-header pagination).
- **Accurate Gradebook Auditing**:
  - Supports one or more observed students (matched by ID or name).
  - Scopes submissions to each course's active grading period and enforces a grading-period start cutoff (via configurable `grading_period_starts` in `YYYY-MM-DD` format and/or Canvas's active grading period `start_date`) so prior nine-weeks and prior-year assignments never leak into reports.
  - Flags assignments whose numeric score matches configured `target_scores` (default `0` or `1`) **or** whose Canvas `missing` flag is `true` (even if ungraded).
  - Automatically excludes `excused` items, unpublished assignments, and `0`-point informational items.
  - Detects courses where the **Grades** tab is hidden/disabled and lists them separately instead of reporting them as having zero issues.
- **Gmail OAuth2 Delivery**:
  - Sends one email per student with clickable course Gradebook and assignment links, HTML table formatting, and a clean plain-text fallback free of Markdown/HTML syntax.
  - Always sends on each scheduled run (including an **All Clear** summary when nothing matches).
  - Uses minimal `gmail.send` scope with a persisted refresh token on a mounted volume.
- **NAS-Ready Scheduling & Alerts**:
  - Runs `supercronic` inside a slim `ruby:3.3-slim` container (`linux/amd64`) with configurable `CRON` and `TZ`.
  - Retries transient Canvas/Gmail errors (3x exponential backoff) and emails a concise failure alert if Canvas fails while Gmail is healthy.

---

## Configuration

Copy the example files:

```bash
mkdir -p config data
cp config.yml.example config/config.yml
cp .env.example .env
```

- **`config/config.yml`**: Canvas URL, default `target_scores`, `grading_period_starts` (`YYYY-MM-DD` dates defining when each grading period begins), optional `exclude_courses`, email recipients, and `students` list (each student can override `target_scores`, `grading_period_starts`, `recipients`, and `exclude_courses`).
- **`.env`**: Secrets and runtime settings (`CANVAS_USERNAME`, `CANVAS_PASSWORD`, `GMAIL_CLIENT_ID`, `GMAIL_CLIENT_SECRET`, `CRON`, `TZ`, `PUID`, `PGID`, `GHCR_OWNER`).

---

## Step 1: Create Gmail OAuth2 Credentials (Google Cloud)

1. Open [Google Cloud Console](https://console.cloud.google.com/) and create (or select) a project.
2. Enable the **Gmail API** (**APIs & Services → Library → Gmail API → Enable**).
3. Configure the **OAuth consent screen** (**Google Auth Platform → Audience / OAuth consent screen**):
   - Choose **External** (for personal `@gmail.com` accounts) and fill in the app name and email.
   - Add the scope `https://www.googleapis.com/auth/gmail.send`.
   - **Important**: Publish the app from **Testing** to **In Production** (you do not need Google verification for personal use—click *Advanced → Go to app (unsafe)* once during `auth-gmail`). Leaving an External app in **Testing** causes Google to expire refresh tokens every **7 days**.
4. Create credentials (**APIs & Services → Credentials → Create Credentials → OAuth client ID**):
   - Application type: **Desktop app**.
   - Copy the **Client ID** and **Client Secret** into `.env` (`GMAIL_CLIENT_ID` and `GMAIL_CLIENT_SECRET`).

---

## Step 2: Publish the Public GHCR Image (GitHub Actions)

1. Push this repository to GitHub (branch `main`).
2. The workflow in `.github/workflows/docker.yml` runs RSpec and RuboCop, then builds and pushes `ghcr.io/<your-github-username>/missing-assignments:latest` (`linux/amd64`).
3. On GitHub, open **Packages → `missing-assignments` → Package settings → Change visibility → Public** so your NAS can pull the image without credentials.

---

## Step 3: Deploy on UGREEN DXP2800 (UGOS Pro Docker)

1. Create a folder on your NAS (for example, `/volume1/docker/missing-assignments`) with:
   ```text
   /volume1/docker/missing-assignments/
   ├── docker-compose.yml
   ├── .env
   ├── config/
   │   └── config.yml
   └── data/                # writable by PUID:PGID; stores gmail_token.json
   ```
2. Set `GHCR_OWNER` in `.env` (or replace the `image:` line in `docker-compose.yml`) with your GitHub username.
3. Confirm your NAS user's UID/GID (`id` via SSH; typically `PUID=1000`, `PGID=1000` on UGOS Pro) and ensure `data/` is owned by that user (`chown 1000:1000 data`).
4. Pull the image:
   ```bash
   docker compose pull
   ```
5. Run one-time Gmail OAuth authorization (use `--manual` over headless SSH):
   ```bash
   docker compose run --rm app auth-gmail --manual
   ```
   Open the printed URL in your browser, approve Gmail send access, and paste the redirected `http://127.0.0.1:8080/callback?code=...&state=...` URL from your browser's address bar back into the terminal. This saves `/data/gmail_token.json`.
   *(If running on a desktop with a browser, omit `--manual` and forward the port: `docker compose run --rm -p 8080:8080 app auth-gmail`.)*
6. Verify Canvas login, observees, courses, grading periods, and Gmail OAuth:
   ```bash
   docker compose run --rm app check
   ```
7. Preview the Markdown report without sending emails:
   ```bash
   docker compose run --rm app run --dry-run
   ```
8. Start the scheduled container (or import the folder as a **Project** in the UGOS Pro Docker app):
   ```bash
   docker compose up -d
   ```

---

## CLI Reference

```bash
# Run scheduled report once now (sends email via Gmail OAuth2 API)
docker compose run --rm app run

# Preview report in Markdown without sending email
docker compose run --rm app run --dry-run

# Run for a single configured student
docker compose run --rm app run --student "Alex Student" --dry-run

# Verify Canvas login, observees, courses, grading periods, and Gmail OAuth token
docker compose run --rm app check

# Authorize / refresh Gmail OAuth token
docker compose run --rm app auth-gmail --manual
```

---

## Local Development & Testing

```bash
bundle install
bundle exec rspec
bundle exec rubocop
```

To run locally against your `.env` and `config/config.yml`:

```bash
bundle exec bin/canvas-report auth-gmail
bundle exec bin/canvas-report check
bundle exec bin/canvas-report run --dry-run
```
