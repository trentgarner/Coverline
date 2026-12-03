require "test_helper"

# The adherence numbers meet the database: schedules and events are read, automatic absences are made and unmade,
# and flags are saved.
class Adherence::SyncTest < ActiveSupport::TestCase
  include AdherenceHelper

  setup do
    @user = users(:agent_a1)
    Schedules::Apply.call(users: [ @user ], dates: [ DATE ], shift_start: "09:00", shift_end: "17:00",
                          blocks: [ { "category" => "lunch", "start_time" => "12:00", "end_time" => "13:00" } ])
  end

  # Events are written directly (not through the recorder) so nothing is synced behind the test's back.
  def put(status, clock, user: @user)
    time = at(clock)
    user.status_events.where(ended_at: nil).update_all(ended_at: time)
    user.status_events.create!(status: statuses(status), started_at: time, source: "phone")
  end

  def rows(clock) = Board::Snapshot.rows_for([ @user ], now: at(clock))
  def pass(clock) = Adherence::Sync.settle([ @user ], now: at(clock)).first

  test "the snapshot reads today's schedule, events and absence into the numbers" do
    put(:available, "09:00")
    row = rows("10:00").first
    assert_equal 3600, row.report.logged_seconds
    assert_equal "working", row.report.scheduled_now
    assert_equal 100.0, row.report.adherence_percent
    assert_equal at("09:00").to_i, row.window.start
    assert_nil row.absence
  end

  test "an automatic absence is created once nobody has logged in by the threshold, and not before" do
    pass("09:59")
    assert_equal 0, Absence.count
    pass("10:00")
    absence = Absence.sole
    assert_equal [ @user, DATE, "auto", nil ], [ absence.user, absence.date, absence.source, absence.created_by ]
    pass("10:01") # running again changes nothing
    assert_equal 1, Absence.count
    assert_equal :absent, rows("10:02").first.report.excluded
  end

  test "logging in removes the automatic absence, and the agent shows as late instead" do
    pass("10:00")
    assert_equal 1, Absence.count
    put(:available, "10:20")
    report = pass("10:21").report                                          # one pass is enough: absence gone, flags from the corrected numbers
    assert_equal 0, Absence.count
    assert_not report.absent
    assert_equal [ at("09:00").to_i, at("10:20").to_i ], report.late
    assert_equal %w[late_login out_of_adherence], @user.flags.order(:kind).pluck(:kind)
  end

  test "a manual absence is never removed by the system, even if the agent logs in" do
    Absence.create!(user: @user, date: DATE, source: "manual", reason: "Called out", created_by: admin)
    put(:available, "09:05")
    pass("11:00")
    assert_equal "manual", Absence.sole.source
  end

  test "an absent agent isn't flagged for lateness or adherence" do
    Absence.create!(user: @user, date: DATE, source: "manual")
    pass("11:00")
    assert_empty @user.flags
  end

  test "no absence is made for a full day off, a day with no schedule, or an inactive-day agent" do
    Schedules::Apply.call(users: [ users(:agent_a2) ], dates: [ DATE ], shift_start: "09:00", shift_end: "17:00", blocks: [ { "category" => "pto", "full_day" => "1" } ])
    Adherence::Sync.settle([ users(:agent_a2), users(:agent_b1) ], now: at("12:00"))
    assert_equal 0, Absence.count
  end

  test "flags are saved for the day and stay in step as the day goes on" do
    put(:available, "09:00")
    put(:break, "10:30")
    pass("10:50")
    flag = @user.flags.find_by!(kind: "long_break")
    assert_equal [ at("10:45"), 20 ], [ flag.occurred_at, flag.minutes ]
    assert_equal statuses(:break).id, flag.status_event.status_id
    pass("11:00")
    assert_equal 30, flag.reload.minutes                                  # still going: minutes grow
    put(:available, "11:05")
    pass("11:06")
    assert_equal 35, flag.reload.minutes
    assert_equal 1, @user.flags.where(kind: "long_break").count
  end

  test "a day is the calendar day in the organization's time zone" do
    organization = organizations(:summit)
    organization.update!(timezone: "Asia/Tokyo")
    @user.reload.schedules.destroy_all
    Schedules::Apply.call(users: [ @user ], dates: [ Date.new(2026, 11, 3) ], shift_start: "09:00", shift_end: "17:00", blocks: [])
    tokyo = ActiveSupport::TimeZone["Asia/Tokyo"]
    @user.status_events.create!(status: statuses(:available), started_at: tokyo.local(2026, 11, 3, 9, 0), source: "phone")
    now = tokyo.local(2026, 11, 3, 9, 30)
    report = Board::Snapshot.rows_for([ @user.reload ], now: now).first.report
    assert_equal [ 1800, "working" ], [ report.logged_seconds, report.scheduled_now ]
    assert_equal tokyo.local(2026, 11, 3, 9, 0).to_i, report.shift.start

    # The very same instant is still the evening of Nov 2 in Chicago, where this agent has nothing scheduled.
    organization.update!(timezone: "America/Chicago")
    assert_nil Board::Snapshot.rows_for([ @user.reload ], now: now).first.report.shift
    assert_equal "2026-11-02", now.in_time_zone("America/Chicago").to_date.iso8601
  end

  test "a day with a clock change is the right length when read from the database" do
    spring = Date.new(2026, 3, 8)
    @user.schedules.destroy_all
    Schedules::Apply.call(users: [ @user ], dates: [ spring ], shift_start: "01:00", shift_end: "05:00", blocks: [])
    @user.status_events.create!(status: statuses(:available), started_at: ZONE.local(2026, 3, 8, 1, 0), source: "phone")
    report = Board::Snapshot.rows_for([ @user.reload ], now: ZONE.local(2026, 3, 8, 5, 0)).first.report
    assert_equal [ 3 * 3600, 3 * 3600, 100.0 ], [ report.logged_seconds, report.scheduled_seconds, report.adherence_percent ]
  end

  test "one agent's failure doesn't stop everyone else being saved" do
    a2 = users(:agent_a2)
    Schedules::Apply.call(users: [ a2 ], dates: [ DATE ], shift_start: "09:00", shift_end: "17:00", blocks: [])
    rows = Board::Snapshot.rows_for([ @user, a2 ], now: at("10:30"))                # neither has logged in: both due an automatic absence
    assert rows.all? { |row| row.report.absence_due }
    Absence.create!(user: @user, date: DATE, source: "manual")                       # another process marks the first agent a moment later
    assert_nothing_raised { assert Adherence::Sync.call(rows) }
    assert_equal "manual", @user.absences.sole.source, "the other process's absence is left alone"
    assert_equal "auto", a2.absences.sole.source, "and the second agent was still saved"
  end

  test "the tick skips agents who have been deactivated" do
    inactive = users(:inactive_agent)
    Schedules::Apply.call(users: [ inactive ], dates: [ DATE ], shift_start: "09:00", shift_end: "17:00", blocks: [])
    travel_to(at("11:00")) { Board::TickJob.perform_now }
    assert_equal 0, inactive.absences.count
    assert_equal [ @user ], Absence.all.map(&:user)                                  # the active, scheduled, absent agent is marked
  end

  test "changed targets change the numbers" do
    put(:available, "09:00")
    put(:break, "09:30")
    assert rows("10:00").first.report.cft_below                             # 50%
    organizations(:summit).update_targets(tst_hours: 8, cft_percent: 40, late_grace_minutes: 3, early_leave_grace_minutes: 3, absence_after_minutes: 60, out_of_adherence_grace_minutes: 5)
    assert_not Board::Snapshot.rows_for([ @user.reload ], now: at("10:00")).first.report.cft_below
  end
end
