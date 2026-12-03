require "test_helper"

# Hand-calculated days (plan section 6, "this math is the product"). The usual shift is 9:00 to 5:00 with a break
# 10:30-10:45, lunch 12:00-1:00 and a break 3:00-3:15. Targets are the defaults: TST 8 hours, CFT 80%, late grace
# 3 minutes, left-early grace 3, absent after 60, out of adherence after 5. Available and On Call count toward CFT.
class Adherence::CalculatorTest < ActiveSupport::TestCase
  include AdherenceHelper

  # --- a perfect day ---

  PERFECT = [ [ :available, "09:00", "10:30" ], [ :break, "10:30", "10:45" ], [ :available, "10:45", "12:00" ], [ :lunch, "12:00", "13:00" ],
              [ :available, "13:00", "15:00" ], [ :break, "15:00", "15:15" ], [ :available, "15:15", "17:00" ], [ :offline, "17:00", nil ] ].freeze

  test "a perfect day: 8h logged, CFT 81.25%, adherence 100%, nothing flagged" do
    r = report(events: events_for(*PERFECT), now: "18:00")
    assert_equal 8 * 3600, r.logged_seconds                       # 9:00 to 5:00
    assert_equal 6.5 * 3600, r.cft_seconds                        # 1h30 + 1h15 + 2h + 1h45 of Available
    assert_in_delta 81.25, r.cft_percent, 0.05                    # 6.5 / 8
    assert_not r.cft_below
    assert_equal [ [ "Lunch", 3600 ], [ "Break", 1800 ] ], r.breakdown   # 60m lunch, two 15m breaks
    assert_equal :met, r.tst_state                                # 8h logged against an 8h target
    assert r.finished
    assert_not r.end_of_day?
    assert_equal [ 8 * 3600, 8 * 3600 ], [ r.scheduled_seconds, r.adherent_seconds ]
    assert_equal 100.0, r.adherence_percent
    assert_empty r.flags
    assert_nil r.late
    assert_nil r.early
    assert_not r.out_now
  end

  # --- TST (total session time) ---

  test "TST counts every status except Offline, including breaks, lunch and unmapped statuses" do
    r = report(events: events_for([ :available, "09:00", "10:00" ], [ :training, "10:00", "11:00" ], [ :offline, "11:00", "11:30" ],
                                  [ :lunch, "11:30", "12:00" ], [ :available, "12:00", nil ]), now: "13:00")
    assert_equal (1 + 1 + 0.5 + 1) * 3600, r.logged_seconds       # 9-10, 10-11, 11:30-12, 12-1; the 30m Offline is out
  end

  test "an open event counts up to now, and nothing after now" do
    r = report(events: events_for([ :available, "09:00", nil ]), now: "09:42")
    assert_equal 42 * 60, r.logged_seconds
  end

  test "an event that began yesterday only counts from midnight" do
    yesterday = FakeEvent.new(1, at("22:00", DATE - 1), nil, STATUSES[:available])
    r = report(events: [ yesterday ], now: "01:00", shift: nil)
    assert_equal 3600, r.logged_seconds                           # midnight to 1:00, not 3 hours
  end

  # Agents may start up to 3:59 late and leave up to 3:59 early (the defaults), so on a 9-5 shift (exactly the 8h target) the TST
  # that must be reached is 8h less those two allowances: 28,800 - 239 - 239 = 28,322 seconds, or 7h 52m 02s.
  test "the required TST is the target, less the allowed late start and early leave when the shift is no longer than that" do
    assert_equal 28_322, report(events: [], now: "10:00").tst_target_seconds                       # a 9-5 shift: 8h less 7m58s
    long_shift = window(finish: "17:30", blocks: [])                                               # 8h30: plenty of slack, so the plain 8h
    assert_equal 28_800, report(events: [], now: "10:00", shift: long_shift).tst_target_seconds
    short_shift = window(start: "09:00", finish: "16:00", blocks: [])                              # 7h shift: 7h less 7m58s = 24,722
    assert_equal 24_722, report(events: [], now: "10:00", shift: short_shift).tst_target_seconds
    assert_equal 28_800 - 118, report(events: [], now: "10:00", targets: targets(late_grace_minutes: 0, early_leave_grace_minutes: 0)).tst_target_seconds   # a grace of 0 allows 0:59 each
    # the allowances are the editable grace periods: 10 minutes each (10:59) comes to 1,318 seconds
    assert_equal 28_800 - 1_318, report(events: [], now: "10:00", targets: targets(late_grace_minutes: 10, early_leave_grace_minutes: 10)).tst_target_seconds
  end

  test "TST state while the day is running: on track while the required TST can still be reached" do
    # logged in at 9:00: at noon 3h logged + 5h left = 8h >= 7h52m02s
    assert_equal :on_track, report(events: events_for([ :available, "09:00", nil ]), now: "12:00").tst_state
    # logged in L seconds late: 8h - L must be >= 28,322, so up to 478 seconds (7m58s) late is still on track...
    assert_equal :on_track, report(events: events_for([ :available, "09:07:58", nil ]), now: "12:00").tst_state
    # ...and one second more is not
    assert_equal :cannot_reach, report(events: events_for([ :available, "09:07:59", nil ]), now: "12:00").tst_state
    # not logged in yet counts the same way: at 9:07:00 there are still 28,380 seconds of shift left
    assert_equal :on_track, report(events: [], now: "09:07").tst_state
    assert_equal :cannot_reach, report(events: [], now: "09:08").tst_state                          # 28,320 left < 28,322
  end

  test "can the target still be reached: time off ahead of now isn't time they can log in for" do
    shift = window(blocks: [ [ "vto", "15:00", "17:00" ] ])                  # target 8h less 2h of VTO = 21,600; less 478 for the allowances = 21,122
    assert_equal 21_122, report(events: [], now: "12:00", shift: shift).tst_target_seconds
    # at noon: 3h logged + (5h left of the shift, less 2h of VTO) = 6h = 21,600: reachable, and exactly 478 seconds of lateness is the limit
    assert_equal :on_track, report(events: events_for([ :available, "09:00", nil ]), now: "12:00", shift: shift).tst_state
    assert_equal :on_track, report(events: events_for([ :available, "09:07:58", nil ]), now: "12:00", shift: shift).tst_state
    assert_equal :cannot_reach, report(events: events_for([ :available, "09:08", nil ]), now: "12:00", shift: shift).tst_state
  end

  test "can the target still be reached: PTO that straddles now only counts the part still ahead" do
    shift = window(blocks: [ [ "pto", "11:00", "13:00" ] ])                  # required 21,122 (as above); at noon 1h of the PTO is behind us, 1h ahead
    # now 12:00: logged 3h; left 5h less the 1h of PTO still ahead = 4h (14,400); 10,800 + 14,400 = 25,200 >= 21,122
    assert_equal :on_track, report(events: events_for([ :available, "09:00", nil ]), now: "12:00", shift: shift).tst_state
    # logged in 9:00-11:00 then offline: 7,200 + 14,400 = 21,600 >= 21,122
    assert_equal :on_track, report(events: events_for([ :available, "09:00", "11:00" ], [ :offline, "11:00", nil ]), now: "12:00", shift: shift).tst_state
    # logged 7,200 - L: needs 21,122 - 14,400 = 6,722, so L can be at most 478 seconds
    assert_equal :on_track, report(events: events_for([ :available, "09:07:58", "11:00" ], [ :offline, "11:00", nil ]), now: "12:00", shift: shift).tst_state
    assert_equal :cannot_reach, report(events: events_for([ :available, "09:07:59", "11:00" ], [ :offline, "11:00", nil ]), now: "12:00", shift: shift).tst_state
  end

  test "can the target still be reached: PTO that is already over doesn't count against the time left" do
    shift = window(blocks: [ [ "pto", "09:00", "11:00" ] ])                  # required 21,122; the agent is expected from 11:00
    assert_equal :on_track, report(events: events_for([ :available, "11:00", nil ]), now: "12:00", shift: shift).tst_state     # 3,600 + 18,000 = 21,600
    assert_equal :on_track, report(events: events_for([ :available, "11:07:58", nil ]), now: "12:00", shift: shift).tst_state  # 21,122 exactly
    assert_equal :cannot_reach, report(events: events_for([ :available, "11:08", nil ]), now: "12:00", shift: shift).tst_state
  end

  test "TST state at the end of the day: met at the required TST, short below it" do
    assert_equal :met, report(events: events_for([ :available, "09:00", "17:00" ]), now: "17:30").tst_state
    # 9:00 to 16:52:02 is exactly 28,322 seconds: met. One second less is short.
    assert_equal :met, report(events: events_for([ :available, "09:00", "16:52:02" ], [ :offline, "16:52:02", nil ]), now: "17:30").tst_state
    short = report(events: events_for([ :available, "09:00", "16:52:01" ], [ :offline, "16:52:01", nil ]), now: "17:30")
    assert_equal :short, short.tst_state
    assert short.finished
    assert short.end_of_day?
    assert_equal :short, report(events: events_for([ :available, "09:00", "16:00" ], [ :offline, "16:00", nil ]), now: "17:30").tst_state   # 7h
  end

  test "TST is met as soon as the target is reached, even with the shift still running" do
    shift = window(finish: "18:00", blocks: [])                   # 9h shift, so 8h is reached at 5:00
    r = report(events: events_for([ :available, "09:00", nil ]), now: "17:00", shift: shift)
    assert_equal :met, r.tst_state
    assert_not r.finished
  end

  test "PTO or VTO lowers that day's TST target by the same time" do
    shift = window(finish: "17:00", blocks: [ [ "vto", "15:00", "17:00" ] ])
    r = report(events: events_for([ :available, "09:00", "15:00" ], [ :offline, "15:00", nil ]), now: "17:30", shift: shift)
    assert_equal 21_122, r.tst_target_seconds                     # 8h less 2h of VTO = 21,600, less the 478 seconds of allowances
    assert_equal :met, r.tst_state                                # 6h logged (21,600)
    assert r.finished
  end

  test "a day with no schedule has no TST target" do
    r = report(events: events_for([ :available, "09:00", nil ]), now: "10:00", shift: nil)
    assert_nil r.tst_target_seconds
    assert_equal :none, r.tst_state
    assert_not r.finished
  end

  # --- CFT (available + on call time as a share of logged-in time) ---

  test "CFT below target: Wrap Up, breaks and lunch pull it down, and the breakdown says where the time went" do
    r = report(events: events_for([ :available, "09:00", "10:00" ], [ :wrap_up, "10:00", "12:00" ], [ :break, "12:00", "12:30" ],
                                  [ :available, "12:30", nil ]), now: "13:00")
    assert_equal 4 * 3600, r.logged_seconds                       # 1h + 2h + 30m + 30m
    assert_equal 1.5 * 3600, r.cft_seconds                        # 1h + 30m available
    assert_in_delta 37.5, r.cft_percent, 0.05
    assert r.cft_below
    assert_in_delta 42.5, r.cft_gap, 0.05                         # 80 - 37.5
    assert_equal [ [ "Wrap Up", 7200 ], [ "Break", 1800 ] ], r.breakdown
  end

  test "On Call counts toward CFT, and exactly on target is not below it" do
    r = report(events: events_for([ :on_call, "09:00", "10:00" ], [ :available, "10:00", "11:00" ], [ :break, "11:00", "11:30" ]), now: "11:30")
    assert_equal 2 * 3600, r.cft_seconds                          # on call + available
    assert_equal 2.5 * 3600, r.logged_seconds
    assert_in_delta 80.0, r.cft_percent, 0.05                     # 2h of 2.5h
    assert_not r.cft_below
  end

  test "CFT is compared exactly, with no rounding at the boundary" do
    start = at("09:00")
    split = lambda do |cft_seconds, other_seconds|
      [ FakeEvent.new(1, start, start + cft_seconds, STATUSES[:available]), FakeEvent.new(2, start + cft_seconds, start + cft_seconds + other_seconds, STATUSES[:break]) ]
    end
    assert_not report(events: split.(800, 200), now: "10:00").cft_below   # 800 of 1000 seconds = 80.0% exactly
    assert report(events: split.(799, 201), now: "10:00").cft_below       # 79.9%
  end

  test "CFT is blank until the agent has been logged in" do
    r = report(events: [], now: "08:00")
    assert_nil r.cft_percent
    assert_not r.cft_below
    assert_empty r.breakdown
  end

  test "changing the CFT target changes who is below it" do
    events = events_for([ :available, "09:00", "10:00" ], [ :break, "10:00", "10:15" ])   # 60 of 75 minutes = 80%
    assert_not report(events: events, now: "10:15").cft_below
    assert report(events: events, now: "10:15", targets: targets(cft_percent: 85)).cft_below
    assert_not report(events: events, now: "10:15", targets: targets(cft_percent: 75)).cft_below
  end

  # --- adherence ---

  test "adherence is the minutes doing the scheduled thing divided by the minutes scheduled so far" do
    # By 12:00: scheduled working 9:00-10:30 (90m), break 15m, working 10:45-12:00 (75m) = 180m.
    # Agent stays on Wrap Up (productive) through the break block, so the break is the only miss: 15m.
    r = report(events: events_for([ :available, "09:00", "10:30" ], [ :wrap_up, "10:30", "10:45" ], [ :available, "10:45", nil ]), now: "12:00")
    assert_equal 180 * 60, r.scheduled_seconds
    assert_equal 165 * 60, r.adherent_seconds
    assert_in_delta 91.7, r.adherence_percent, 0.05               # 165 / 180
  end

  test "a scheduled break needs a Break status, lunch a Lunch status, a meeting a Meeting status; working takes any productive status" do
    shift = window(blocks: [ [ "break", "10:00", "10:15" ], [ "lunch", "12:00", "13:00" ], [ "meeting", "14:00", "14:30" ] ])
    events = events_for([ :on_call, "09:00", "10:00" ], [ :break, "10:00", "10:15" ], [ :wrap_up, "10:15", "12:00" ], [ :lunch, "12:00", "13:00" ],
                        [ :available, "13:00", "14:00" ], [ :meeting, "14:00", "14:30" ], [ :available, "14:30", nil ])
    r = report(events: events, now: "15:00", shift: shift)
    assert_equal 6 * 3600, r.scheduled_seconds                    # 9:00 to 15:00
    assert_equal 6 * 3600, r.adherent_seconds
    assert_equal 100.0, r.adherence_percent
  end

  test "doing the wrong kind of thing is a miss: lunch on a break, training while scheduled to work" do
    shift = window(blocks: [ [ "break", "10:00", "10:15" ] ])
    r = report(events: events_for([ :available, "09:00", "10:00" ], [ :lunch, "10:00", "10:15" ], [ :training, "10:15", "11:00" ]), now: "11:00", shift: shift)
    assert_equal 120 * 60, r.scheduled_seconds
    assert_equal 60 * 60, r.adherent_seconds                      # only 9:00-10:00 matched
    assert_equal 50.0, r.adherence_percent
  end

  test "time before the first status counts as a miss" do
    r = report(events: events_for([ :available, "09:30", nil ]), now: "10:00", shift: window(blocks: []))
    assert_equal 3600, r.scheduled_seconds
    assert_equal 1800, r.adherent_seconds                         # nothing recorded for the first 30 minutes
  end

  test "PTO and VTO time is not scheduled, so it is not judged" do
    shift = window(blocks: [ [ "vto", "09:00", "11:00" ] ])
    r = report(events: events_for([ :offline, "09:00", "11:00" ], [ :available, "11:00", nil ]), now: "12:00", shift: shift)
    assert_equal 3600, r.scheduled_seconds                        # only 11:00-12:00
    assert_equal 100.0, r.adherence_percent
  end

  test "adherence stops counting at the end of the shift" do
    r = report(events: events_for([ :available, "09:00", "17:00" ], [ :offline, "17:00", nil ]), now: "20:00", shift: window(blocks: []))
    assert_equal 8 * 3600, r.scheduled_seconds
    assert_equal 100.0, r.adherence_percent
  end

  test "no schedule means no adherence, and time before the shift isn't counted" do
    assert_nil report(events: events_for([ :available, "09:00", nil ]), now: "10:00", shift: nil).adherence_percent
    before = report(events: [], now: "08:00")
    assert_equal 0, before.scheduled_seconds
    assert_nil before.adherence_percent
  end

  # --- what they should be doing right now ---

  test "scheduled now: working, break, lunch, off before and after the shift, PTO, and blank with no schedule" do
    { "08:59" => "off", "09:00" => "working", "10:29" => "working", "10:30" => "break", "10:45" => "working", "12:00" => "lunch",
      "13:00" => "working", "16:59" => "working", "17:00" => "off" }.each do |clock, expected|
      assert_equal expected, report(events: [], now: clock).scheduled_now, clock
    end
    pto = window(blocks: [ [ "pto", "13:00", "14:00" ] ])
    assert_equal "pto", report(events: [], now: "13:30", shift: pto).scheduled_now
    assert_nil report(events: [], now: "13:30", shift: nil).scheduled_now
  end

  # --- absence, time off, and who is left out of the lists ---

  test "an absent agent is excluded from TST, CFT and the lists, but adherence still counts against them" do
    r = report(events: [], now: "10:00", absence: Object.new)
    assert r.absent
    assert_equal :absent, r.excluded
    assert_equal :excluded, r.tst_state
    assert_not r.cft_below
    assert_not r.out_now
    assert_not r.end_of_day?
    assert_equal 0.0, r.adherence_percent                         # 60 minutes scheduled, none worked
  end

  test "a full day of PTO or VTO excludes the agent from everything and isn't an absence" do
    r = report(events: [], now: "10:00", shift: window(blocks: [ [ "pto", "09:00", "17:00" ] ]))
    assert_equal :full_day_off, r.excluded
    assert_equal :excluded, r.tst_state
    assert_not r.absence_due
    assert_nil r.adherence_percent
    assert_empty r.flags
  end

  # --- the calendar day, daylight saving, and shifts past midnight ---

  def schedule_for(date, from, to, blocks = [])
    Struct.new(:date, :shift_start, :shift_end, :blocks).new(date, Time.utc(2000, 1, 1, *from), Time.utc(2000, 1, 1, *to), blocks)
  end

  test "overnight shifts are cut off at the end of their day" do
    window = Adherence::ScheduleWindow.for(schedule_for(DATE, [ 22, 0 ], [ 6, 0 ]), zone: ZONE, day_end: at("00:00", DATE + 1))
    assert_equal [ at("22:00").to_i, at("00:00", DATE + 1).to_i ], [ window.start, window.finish ]
    assert window.clipped
    assert_not Adherence::ScheduleWindow.for(schedule_for(DATE, [ 9, 0 ], [ 17, 0 ]), zone: ZONE, day_end: at("00:00", DATE + 1)).clipped
  end

  test "an overnight shift is judged for adherence up to midnight, but never held to a whole day's TST target" do
    window = Adherence::ScheduleWindow.for(schedule_for(DATE, [ 22, 0 ], [ 6, 0 ]), zone: ZONE, day_end: at("00:00", DATE + 1))
    r = report(events: events_for([ :available, "22:00", nil ]), now: "23:30", shift: window)
    assert_equal [ 5400, 5400 ], [ r.scheduled_seconds, r.adherent_seconds ]     # 22:00-23:30, matched
    assert_equal 100.0, r.adherence_percent
    assert_equal "working", r.scheduled_now
    assert_nil r.tst_target_seconds                                              # the other 6 hours fall on tomorrow
    assert_equal :none, r.tst_state                                              # so no "can't reach 8 hours" false alarm
    assert_not r.finished
    assert_not r.end_of_day?
  end

  test "a day with a clock change: a 1 AM to 5 AM shift on the spring-forward day is 3 real hours" do
    spring = Date.new(2026, 3, 8)                                                # 1:00 CST, then 2:00 jumps to 3:00 CDT
    window = Adherence::ScheduleWindow.for(schedule_for(spring, [ 1, 0 ], [ 5, 0 ]), zone: ZONE, day_end: ZONE.local(2026, 3, 9).to_i)
    assert_equal 3 * 3600, window.finish - window.start
    day_start = ZONE.local(2026, 3, 8)
    events = [ FakeEvent.new(1, ZONE.local(2026, 3, 8, 1, 0), nil, STATUSES[:available]) ]
    r = Adherence::Calculator.call(day_start: day_start, day_end: ZONE.local(2026, 3, 9), now: ZONE.local(2026, 3, 8, 5, 0), events: events,
                                   shift: window, absence: nil, targets: targets)
    assert_equal [ 3 * 3600, 3 * 3600 ], [ r.logged_seconds, r.scheduled_seconds ]  # three real hours, not four
    assert_equal 100.0, r.adherence_percent
    assert_equal 23 * 3600, ZONE.local(2026, 3, 9).to_i - day_start.to_i              # and the day itself is 23 hours long
  end

  test "schedule times become real instants, so a day with a clock change is the right length" do
    fall_back = schedule_for(Date.new(2026, 11, 1), [ 0, 30 ], [ 3, 30 ])   # 2:00 AM CDT becomes 1:00 AM CST: 1:00-2:00 happens twice
    window = Adherence::ScheduleWindow.for(fall_back, zone: ZONE, day_end: ZONE.local(2026, 11, 2).to_i)
    assert_equal 4 * 3600, window.finish - window.start           # four real hours, not three
    spring = schedule_for(Date.new(2026, 3, 8), [ 0, 30 ], [ 3, 30 ])       # 2:00 AM CST jumps to 3:00 AM CDT
    window = Adherence::ScheduleWindow.for(spring, zone: ZONE, day_end: ZONE.local(2026, 3, 9).to_i)
    assert_equal 2 * 3600, window.finish - window.start           # two real hours, not three
  end

  test "blocks keep their place in the shift when converted" do
    block = Struct.new(:category, :start_time, :end_time).new("lunch", Time.utc(2000, 1, 1, 12, 0), Time.utc(2000, 1, 1, 13, 0))
    window = Adherence::ScheduleWindow.for(schedule_for(DATE, [ 9, 0 ], [ 17, 0 ], [ block ]), zone: ZONE, day_end: at("00:00", DATE + 1))
    assert_equal [ [ "lunch", at("12:00").to_i, at("13:00").to_i ] ], window.blocks.map { |b| [ b.category, b.from, b.to ] }
  end
end
