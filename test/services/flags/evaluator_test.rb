require "test_helper"

# The markers and flags (plan section 6). Same usual day as the calculator tests: shift 9:00-5:00, break 10:30-10:45,
# lunch 12:00-1:00, break 3:00-3:15. Defaults: late grace 3 minutes, left-early grace 3, absent after 60,
# out of adherence after 5, break limit 15 minutes, lunch limit 60.
class Flags::EvaluatorTest < ActiveSupport::TestCase
  include AdherenceHelper

  def secs(clock) = at(clock).to_i

  # --- late login ---

  # The grace counts whole minutes: a grace of 3 allows up to 3 minutes 59 seconds, and 4:00 is late.
  test "on time, or within the grace, is not late" do
    assert_nil report(events: events_for([ :available, "09:00", nil ]), now: "10:00").late
    assert_nil report(events: events_for([ :available, "09:03", nil ]), now: "10:00").late
    assert_nil report(events: events_for([ :available, "09:03:59", nil ]), now: "10:00").late         # 3m59s: still allowed
    assert_empty flags_of(report(events: events_for([ :available, "09:03:59", nil ]), now: "10:00"), "late_login")
  end

  test "a full minute past the grace is late, with the gap from shift start to login" do
    r = report(events: events_for([ :available, "09:04", nil ]), now: "10:00")                       # 4:00 late
    assert_equal [ secs("09:00"), secs("09:04") ], r.late
    late = flags_of(r, "late_login").sole
    assert_equal [ secs("09:00"), 4 ], [ late.occurred_at, late.minutes ]
  end

  test "late by ten minutes: marker from 9:00 to 9:10, and 10 minutes out of adherence" do
    r = report(events: events_for([ :available, "09:10", nil ]), now: "10:00")
    assert_equal [ secs("09:00"), secs("09:10") ], r.late
    assert_equal 10, flags_of(r, "late_login").sole.minutes
    ooa = flags_of(r, "out_of_adherence").sole
    assert_equal [ secs("09:00"), 10 ], [ ooa.occurred_at, ooa.minutes ]
    assert_equal secs("09:10"), r.login_at
  end

  test "not logged in yet: the late marker grows with the clock once past the grace" do
    assert_nil report(events: [], now: "09:03").late
    assert_nil report(events: [], now: "09:03:59").late
    assert_equal [ secs("09:00"), secs("09:04") ], report(events: [], now: "09:04").late
    r = report(events: [], now: "09:20")
    assert_equal [ secs("09:00"), secs("09:20") ], r.late
    assert_nil r.login_at
  end

  test "already logged in before the shift is on time" do
    r = report(events: events_for([ :available, "08:45", nil ]), now: "10:00")
    assert_nil r.late
    assert_equal secs("09:00"), r.login_at
  end

  test "logged out before the shift and back after the grace is late from shift start" do
    r = report(events: events_for([ :available, "08:00", "08:30" ], [ :offline, "08:30", "09:20" ], [ :available, "09:20", nil ]), now: "10:00")
    assert_equal [ secs("09:00"), secs("09:20") ], r.late
  end

  test "a changed late grace changes who is late" do
    events = events_for([ :available, "09:08", nil ])
    assert report(events: events, now: "10:00").late
    assert_nil report(events: events, now: "10:00", targets: targets(late_grace_minutes: 10)).late
  end

  test "PTO at the start of the shift moves the expected login to when it ends" do
    shift = window(blocks: [ [ "pto", "09:00", "11:00" ], [ "lunch", "13:00", "14:00" ] ])
    assert_nil report(events: events_for([ :available, "11:03", nil ]), now: "12:00", shift: shift).late
    r = report(events: events_for([ :available, "11:10", nil ]), now: "12:00", shift: shift)
    assert_equal [ secs("11:00"), secs("11:10") ], r.late
  end

  # --- absence ---

  test "a status that begins at this very second counts as logged in now (no length yet, but they are there)" do
    r = report(events: events_for([ :available, "10:25", nil ]), now: "10:25")
    assert_not r.absence_due
    assert_equal secs("10:25"), r.login_at
    assert_equal [ secs("09:00"), secs("10:25") ], r.late
    assert_equal 0, r.logged_seconds
    assert_nil r.early
    offline_now = report(events: events_for([ :available, "09:00", "10:25" ], [ :offline, "10:25", nil ]), now: "10:25")
    assert_not offline_now.absence_due                                     # logged in until this second, so not a no-show
  end

  test "an absence is due once nobody has logged in by the threshold, and not a second before" do
    assert_not report(events: [], now: "09:59").absence_due
    assert report(events: [], now: "10:00").absence_due                   # 60 minutes after 9:00
    assert_not report(events: [], now: "08:00").absence_due               # shift hasn't started
  end

  test "logging in at all stops an absence being due" do
    assert_not report(events: events_for([ :available, "10:20", nil ]), now: "10:30").absence_due
    assert_not report(events: events_for([ :available, "09:50", "10:05" ], [ :offline, "10:05", nil ]), now: "11:00").absence_due
  end

  test "the absence threshold is editable" do
    assert report(events: [], now: "09:30", targets: targets(absence_after_minutes: 30)).absence_due
    assert_not report(events: [], now: "09:59", targets: targets(absence_after_minutes: 90)).absence_due
  end

  test "absence is due even when a manual absence already exists, and an absent agent gets no lateness or adherence flags" do
    r = report(events: [], now: "10:30", absence: Object.new)
    assert r.absence_due
    assert_empty r.flags
    assert_nil r.late
  end

  test "no absence is due for a day off or with no schedule" do
    assert_not report(events: [], now: "11:00", shift: nil).absence_due
    assert_not report(events: [], now: "11:00", shift: window(blocks: [ [ "vto", "09:00", "17:00" ] ])).absence_due
  end

  # --- left early ---

  test "going offline mid-shift and not coming back is a left-early marker from the logout to the shift end" do
    r = report(events: events_for([ :available, "09:00", "14:00" ], [ :offline, "14:00", nil ]), now: "14:30")
    assert_equal [ secs("14:00"), secs("17:00") ], r.early
    early = flags_of(r, "early_logout").sole
    assert_equal [ secs("14:00"), 180 ], [ early.occurred_at, early.minutes ]
  end

  test "leaving within the grace of the shift end is not leaving early; a full minute more is" do
    assert_nil report(events: events_for([ :available, "09:00", "16:57" ], [ :offline, "16:57", nil ]), now: "17:30").early
    assert_nil report(events: events_for([ :available, "09:00", "16:56:01" ], [ :offline, "16:56:01", nil ]), now: "17:30").early   # 3m59s early: allowed
    r = report(events: events_for([ :available, "09:00", "16:56" ], [ :offline, "16:56", nil ]), now: "17:30")                    # 4:00 early
    assert_equal [ secs("16:56"), secs("17:00") ], r.early
    assert_equal 4, flags_of(r, "early_logout").sole.minutes
  end

  test "coming back removes the marker" do
    r = report(events: events_for([ :available, "09:00", "14:00" ], [ :offline, "14:00", "14:20" ], [ :available, "14:20", nil ]), now: "15:00")
    assert_nil r.early
  end

  test "a logout that starts inside a scheduled break isn't left-early while the shift runs, but is once it ends" do
    events = events_for([ :available, "09:00", "15:05" ], [ :offline, "15:05", nil ])      # break block is 15:00-15:15
    assert_nil report(events: events, now: "15:10").early
    r = report(events: events, now: "17:00")
    assert_equal [ secs("15:05"), secs("17:00") ], r.early
  end

  test "never having logged in is absence or lateness, not leaving early" do
    assert_nil report(events: [], now: "15:00").early
  end

  test "VTO at the end of the shift means leaving when it starts is not leaving early" do
    shift = window(blocks: [ [ "lunch", "12:00", "13:00" ], [ "vto", "15:00", "17:00" ] ])
    r = report(events: events_for([ :available, "09:00", "15:00" ], [ :offline, "15:00", nil ]), now: "16:00", shift: shift)
    assert_nil r.early
    r = report(events: events_for([ :available, "09:00", "14:00" ], [ :offline, "14:00", nil ]), now: "16:00", shift: shift)
    assert_equal [ secs("14:00"), secs("15:00") ], r.early                 # the gap runs to the end of the work, 3:00
  end

  test "a changed left-early grace changes the result" do
    events = events_for([ :available, "09:00", "16:50" ], [ :offline, "16:50", nil ])     # 10 minutes before the shift ends
    assert_equal [ secs("16:50"), secs("17:00") ], report(events: events, now: "17:30").early
    assert_nil report(events: events, now: "17:30", targets: targets(early_leave_grace_minutes: 15)).early
  end

  # --- unscheduled logout ---

  test "going offline while scheduled to work is an unscheduled logout, even if they come back" do
    r = report(events: events_for([ :available, "09:00", "10:00" ], [ :offline, "10:00", "10:20" ], [ :available, "10:20", nil ]), now: "11:00")
    flag = flags_of(r, "unscheduled_logout").sole
    assert_equal [ secs("10:00"), 20 ], [ flag.occurred_at, flag.minutes ]
  end

  test "going offline inside a scheduled break or lunch is not an unscheduled logout" do
    r = report(events: events_for([ :available, "09:00", "12:00" ], [ :offline, "12:00", "13:00" ], [ :available, "13:00", nil ]), now: "14:00")
    assert_empty flags_of(r, "unscheduled_logout")
  end

  test "logging out at the end of the shift is not an unscheduled logout" do
    r = report(events: events_for([ :available, "09:00", "17:00" ], [ :offline, "17:00", nil ]), now: "18:00")
    assert_empty flags_of(r, "unscheduled_logout")
  end

  # --- long breaks and lunches (limit set on each status) ---

  test "a break over its limit is flagged from the moment it went over, with its full length" do
    r = report(events: events_for([ :available, "09:00", "10:30" ], [ :break, "10:30", "10:50" ], [ :available, "10:50", nil ]), now: "11:00")
    flag = flags_of(r, "long_break").sole
    assert_equal [ secs("10:45"), 20, 2 ], [ flag.occurred_at, flag.minutes, flag.status_event_id ]
  end

  test "a break exactly at its limit is not long; one second over is" do
    exact = report(events: events_for([ :available, "09:00", "10:30" ], [ :break, "10:30", "10:45" ], [ :available, "10:45", nil ]), now: "11:00")
    assert_empty flags_of(exact, "long_break")
    over = [ FakeEvent.new(1, at("10:30"), at("10:45") + 1, STATUSES[:break]) ]
    assert_equal 1, flags_of(report(events: over, now: "11:00"), "long_break").size
  end

  test "a break still going is flagged live once it passes the limit" do
    events = events_for([ :break, "10:30", nil ])
    assert_empty flags_of(report(events: events, now: "10:45"), "long_break")
    flag = flags_of(report(events: events, now: "10:50"), "long_break").sole
    assert_equal 20, flag.minutes
  end

  test "a lunch over its limit is a long lunch" do
    r = report(events: events_for([ :lunch, "12:00", "13:05" ], [ :available, "13:05", nil ]), now: "14:00")
    flag = flags_of(r, "long_lunch").sole
    assert_equal [ secs("13:00"), 65 ], [ flag.occurred_at, flag.minutes ]
    assert_empty flags_of(report(events: events_for([ :lunch, "12:00", "13:00" ]), now: "14:00"), "long_lunch")
  end

  test "back-to-back events of the same break status count as one break" do
    r = report(events: events_for([ :break, "10:30", "10:40" ], [ :break, "10:40", "10:50" ]), now: "11:00")
    assert_equal 20, flags_of(r, "long_break").sole.minutes                # 10 + 10 minutes with no gap
  end

  test "two separate short breaks are not a long break" do
    r = report(events: events_for([ :break, "10:30", "10:40" ], [ :available, "10:40", "11:00" ], [ :break, "11:00", "11:10" ]), now: "12:00")
    assert_empty flags_of(r, "long_break")
  end

  test "a status with no time limit is never long, and non-break statuses aren't checked" do
    no_limit = FakeStatus.new(9, "Long Break", "break", false, false, nil)
    r = report(events: [ FakeEvent.new(1, at("10:30"), at("12:00"), no_limit) ], now: "12:30")
    assert_empty flags_of(r, "long_break")
    assert_empty flags_of(report(events: events_for([ :training, "09:00", "12:00" ]), now: "12:30"), "long_break")
  end

  test "long breaks are still flagged for agents with no schedule" do
    r = report(events: events_for([ :break, "10:30", "11:00" ]), now: "11:30", shift: nil)
    assert_equal 1, flags_of(r, "long_break").size
  end

  # --- out of adherence ---

  test "out of adherence is only flagged after the grace, and shown live while it lasts" do
    # break block starts 10:30; the agent stays Available (not a break status)
    events = events_for([ :available, "09:00", nil ])
    at_grace = report(events: events, now: "10:35")                         # 5 minutes exactly: not over the grace
    assert_not at_grace.out_now
    assert_equal 0, at_grace.out_seconds
    assert_empty flags_of(at_grace, "out_of_adherence")
    over = report(events: events, now: "10:36")
    assert over.out_now
    assert_equal 6 * 60, over.out_seconds
    assert_equal [ [ secs("10:30"), 6 ] ], flags_of(over, "out_of_adherence").map { |f| [ f.occurred_at, f.minutes ] }
  end

  test "getting back in line ends it, but the stretch stays flagged for the day" do
    r = report(events: events_for([ :available, "09:00", "10:30" ], [ :available, "10:30", "10:42" ], [ :break, "10:42", "10:45" ], [ :available, "10:45", nil ]), now: "11:00")
    assert_not r.out_now
    flag = flags_of(r, "out_of_adherence").sole
    assert_equal [ secs("10:30"), 12 ], [ flag.occurred_at, flag.minutes ]  # 10:30-10:42 on Available during a break
  end

  test "separate stretches are separate flags" do
    events = events_for([ :available, "09:00", "10:30" ], [ :training, "10:30", "10:45" ], [ :available, "10:45", "11:00" ],
                        [ :training, "11:00", "11:10" ], [ :available, "11:10", nil ])
    r = report(events: events, now: "12:00", shift: window(blocks: []))
    assert_equal [ [ secs("10:30"), 15 ], [ secs("11:00"), 10 ] ], flags_of(r, "out_of_adherence").map { |f| [ f.occurred_at, f.minutes ] }
  end

  test "a stretch that crosses statuses but never matches is one flag" do
    events = events_for([ :available, "09:00", "10:30" ], [ :training, "10:30", "10:35" ], [ :meeting, "10:35", "10:50" ], [ :available, "10:50", nil ])
    r = report(events: events, now: "12:00", shift: window(blocks: []))
    assert_equal [ [ secs("10:30"), 20 ] ], flags_of(r, "out_of_adherence").map { |f| [ f.occurred_at, f.minutes ] }
  end

  test "not being in adherence isn't judged outside the shift or during time off" do
    r = report(events: events_for([ :offline, "08:00", nil ]), now: "08:45")
    assert_not r.out_now
    assert_empty flags_of(r, "out_of_adherence")
    shift = window(blocks: [ [ "vto", "09:00", "11:00" ] ])
    assert_not report(events: events_for([ :offline, "09:00", "11:00" ], [ :available, "11:00", nil ]), now: "11:30", shift: shift).out_now
  end

  test "an absent agent is not out of adherence" do
    r = report(events: [], now: "10:30", absence: Object.new)
    assert_not r.out_now
  end

  test "the out of adherence grace is editable" do
    events = events_for([ :available, "09:00", nil ])
    assert report(events: events, now: "10:36").out_now
    assert_not report(events: events, now: "10:36", targets: targets(out_of_adherence_grace_minutes: 10)).out_now
  end

  test "once the shift is over nobody is out of adherence now, but the stretch stays flagged" do
    r = report(events: events_for([ :wrap_up, "09:00", "16:00" ], [ :break, "16:00", nil ]), now: "17:30", shift: window(blocks: []))
    assert_not r.out_now                                                   # on Break from 4:00 to 5:00 while scheduled to work: a miss, but over
    assert_equal [ [ secs("16:00"), 60 ] ], flags_of(r, "out_of_adherence").map { |f| [ f.occurred_at, f.minutes ] }
  end

  test "every scheduled block missed is its own stretch: Wrap Up through both breaks and lunch" do
    r = report(events: events_for([ :wrap_up, "09:00", "16:00" ], [ :break, "16:00", nil ]), now: "17:30")
    assert_equal [ [ "10:30", 15 ], [ "12:00", 60 ], [ "15:00", 15 ], [ "16:00", 60 ] ].map { |c, m| [ secs(c), m ] },
                 flags_of(r, "out_of_adherence").map { |f| [ f.occurred_at, f.minutes ] }
  end

  test "at the very second the shift ends, or time off begins, nobody is out of adherence now" do
    stuck = events_for([ :training, "09:00", nil ])
    assert report(events: stuck, now: "16:59:59", shift: window(blocks: [])).out_now
    at_end = report(events: stuck, now: "17:00", shift: window(blocks: []))
    assert_not at_end.out_now                                              # 17:00:00 is after the shift
    assert_equal 1, flags_of(at_end, "out_of_adherence").size              # but the stretch is still flagged
    vto = window(blocks: [ [ "vto", "15:30", "17:00" ] ])
    assert report(events: stuck, now: "15:29:59", shift: vto).out_now
    assert_not report(events: stuck, now: "15:30", shift: vto).out_now     # time off starts at 15:30:00
  end
end
