# Coverline — Real-Time Agent Board

Live agent status, time in status, adherence against the schedule, and team totals on one screen.
The full plan is in `coverline-build-plan.md` (source of truth); it is built one phase at a time.

**Stack:** Rails 8.1 · Ruby 3.4.11 · PostgreSQL 17 · Hotwire · Bootstrap 5 · Pundit · Solid Cable / Queue / Cache (all in the one Postgres database)

## Status

- [x] Phase 1: foundation, auth, roles, Pundit
- [x] Phase 2: admin setup (agents, teams, team access, statuses, audit log)
- [x] Phase 3: status engine (webhook, status events, manual override, bin/simulate)
- [x] Phase 4: live board (filters, sorting, live timers, footer counts, today's bar)
- [x] Phase 5: schedules (week grid, day editor, copy to rest of week, bulk apply, PTO / VTO)
- [ ] Phase 6: adherence, TST, CFT and markers
- [ ] Phase 7: real phone test

## Run it locally

```sh
rvm use 3.4.11
bundle install
yarn install
bin/rails db:create db:migrate db:seed
bin/dev            # Rails server + Sass watcher -> http://localhost:3000
```

Seeded fake logins (password `password`): `super@example.com` (Super User), `admin@example.com` (Admin),
`maya@example.com` (Manager of Teams A and B), `marco@example.com` (Manager of Team C), and 24 agents
(e.g. `alex.dunmore@example.com`), plus 8 colored statuses with phone codes. Seed data is all invented, and `db/seeds.rb` does nothing in production.

## Live events (Phase 3)

The phone system posts agent status changes to `POST /api/v1/status_events` with `Authorization: Bearer <key>`.
A Super User generates the key and sees the URL on the **Integration** screen. Each event needs an `event_id`,
so retries are harmless. Try it without a phone system:

```sh
bin/rails server
bin/rails coverline:dev_api_key           # prints a key (development only)
COVERLINE_API_KEY=cvl_... bin/simulate    # moves the seeded agents between statuses every few seconds
```

`bin/simulate --help`-style options are listed at the top of the script (`--interval`, `--moves`, `--count`, `--rounds`, `--url`).

## The board (Phase 4)

`/board` (managers and up). One row per agent grouped by team: status pill, live time-in-status timer, first login today,
and a horizontal bar of today's statuses with a "now" line. Rows update over Turbo Streams the moment the webhook (or a
manual override) records a change; the footer counts, filters and sorting run in the browser, so they stay right as rows change.
Admins and Super Users watch the whole organization; managers only the teams they were granted.

## Schedules (Phase 5)

Admins and Super Users only (managers and agents can't change schedules). **Schedules** in the menu opens a week grid of
agents by day; click a cell to set that agent's shift, breaks, lunches, meetings, and PTO / VTO. PTO and VTO can be a few
hours or a full day (a full day replaces that day's breaks and lunches). "Rest of week (Mon-Fri)" copies a day forward;
**Bulk apply** puts one shift on many agents across a date range. Applying always replaces what was on those days, is
all-or-nothing, and is written to the audit log. Default break and lunch lengths (15 and 60 minutes) are set per
organization at the bottom of the Schedules page. Times are in the organization's time zone. A shift whose end is earlier than its start (10 PM to 6 AM) is overnight and
ends the next day; it belongs to the day it starts, and can't run into the same agent's next shift.

## Tests

```sh
bin/rails test           # unit + request tests
bin/rails test:system    # real headless Chrome: status preview, drag-reorder, password generator
```

`test/policies/matrix_test.rb` is the permission matrix from plan section 2, row by row.

## First login in production

Production starts empty (the seed file does nothing there), so the first organization and Super User are created once,
on purpose, from environment variables. Set these (in Railway's Variables, or on the command line), then run the task:

```sh
COVERLINE_ORG_NAME='<company name>' COVERLINE_FIRST_NAME='<first>' COVERLINE_LAST_NAME='<last>' \
COVERLINE_SUPER_EMAIL='<email>' COVERLINE_SUPER_PASSWORD='<password, at least 8 characters>' \
  bin/rails coverline:create_super_user
```

`COVERLINE_ORG_TIMEZONE` is optional (default `America/Chicago`). The task refuses to run if a Super User already exists, never
prints the password, and stores only its digest. Afterwards delete `COVERLINE_SUPER_PASSWORD` from the environment. The
password can be changed later under Agents → Edit on your own record.

## Production (Railway)

- Database: Railway Postgres via `DATABASE_URL`. App data, Solid Queue, Solid Cache and Solid Cable all share it; their tables are normal migrations, so `bin/rails db:migrate` creates everything.
- Secrets live in environment variables (`SECRET_KEY_BASE` / `RAILS_MASTER_KEY`, `DATABASE_URL`), never in the repo.
- Set `SOLID_QUEUE_IN_PUMA=1` to run background jobs inside the web process.
- No Kamal. Deployment walkthrough comes when we're ready.
