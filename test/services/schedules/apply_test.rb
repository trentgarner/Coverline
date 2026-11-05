require "test_helper"

class Schedules::ApplyTest < ActiveSupport::TestCase
  MONDAY = Date.new(2026, 11, 2)
  WEEK = (MONDAY..(MONDAY + 4)).to_a
  BLOCKS = [ { "category" => "break", "start_time" => "10:30", "end_time" => "10:45" },
             { "category" => "lunch", "start_time" => "12:00", "end_time" => "13:00" } ].freeze

  def apply(users: [ agent ], dates: [ MONDAY ], start: "09:00", finish: "17:30", blocks: BLOCKS)
    Schedules::Apply.call(users: users, dates: dates, shift_start: start, shift_end: finish, blocks: blocks)
  end

  test "puts the shift and its blocks on every agent for every day" do
    users = [ users(:agent_a1), users(:agent_a2), users(:agent_b1) ]
    result = apply(users: users, dates: WEEK)
    assert result.ok?
    assert_equal 15, result.schedules.size
    assert_equal 15, Schedule.count
    assert_equal 30, ScheduleBlock.count
    assert Schedule.all.all? { |s| s.shift_text == "9:00 AM–5:30 PM" && s.blocks.map(&:category) == %w[break lunch] }
  end

  test "replaces what was on those days, blocks included, and leaves other days alone" do
    apply(dates: [ MONDAY, MONDAY + 1 ], start: "08:00", finish: "16:00",
          blocks: [ { "category" => "meeting", "start_time" => "14:00", "end_time" => "15:00" } ])
    apply(dates: [ MONDAY ])
    monday = agent.schedules.find_by!(date: MONDAY)
    assert_equal "9:00 AM–5:30 PM", monday.shift_text
    assert_equal %w[break lunch], monday.blocks.map(&:category)
    tuesday = agent.schedules.find_by!(date: MONDAY + 1)
    assert_equal "8:00 AM–4:00 PM", tuesday.shift_text
    assert_equal %w[meeting], tuesday.blocks.map(&:category)
    assert_equal 2, Schedule.count
    assert_equal 3, ScheduleBlock.count
  end

  test "all or nothing: one bad block saves nothing" do
    result = apply(users: [ users(:agent_a1), users(:agent_a2) ], dates: WEEK,
                   blocks: [ { "category" => "lunch", "start_time" => "17:00", "end_time" => "18:00" } ])
    assert_not result.ok?
    assert_equal [ "Lunch 5:00 PM–6:00 PM falls outside the shift." ], result.errors
    assert_equal 0, Schedule.count
  end

  test "a failed apply leaves an existing schedule untouched" do
    apply
    result = apply(start: "17:00", finish: "09:00")
    assert_not result.ok?
    assert_equal "9:00 AM–5:30 PM", agent.schedules.first.shift_text
    assert_equal 2, ScheduleBlock.count
  end

  test "needs at least one agent and one day" do
    assert_equal [ "Choose at least one agent." ], apply(users: []).errors
    assert_equal [ "Choose at least one day." ], apply(dates: []).errors
  end

  test "a full day of PTO spans the shift and replaces that day's breaks and lunch" do
    result = apply(blocks: BLOCKS + [ { "category" => "pto", "full_day" => "1" } ])
    assert result.ok?
    blocks = result.schedules.first.blocks.reload
    assert_equal %w[pto], blocks.map(&:category)
    assert blocks.first.full_day?
  end

  test "PTO or VTO by the hour is an ordinary block, next to the breaks" do
    result = apply(blocks: BLOCKS + [ { "category" => "vto", "start_time" => "15:30", "end_time" => "17:30" } ])
    assert result.ok?
    blocks = result.schedules.first.blocks.reload
    assert_equal %w[break lunch vto], blocks.map(&:category)
    assert_not blocks.last.full_day?
    assert_equal 120, blocks.last.minutes
  end

  test "full day only means something for PTO and VTO" do
    result = apply(blocks: [ { "category" => "break", "start_time" => "10:30", "end_time" => "10:45", "full_day" => "1" } ])
    assert result.ok?
    assert_equal "10:30 AM–10:45 AM", result.schedules.first.blocks.first.span_text
  end

  test "blank rows are ignored" do
    result = apply(blocks: [ { "category" => "", "start_time" => "", "end_time" => "" } ] + BLOCKS)
    assert result.ok?
    assert_equal 2, result.schedules.first.blocks.size
  end

  test "a row with times but no type is an error" do
    result = apply(blocks: [ { "category" => "", "start_time" => "10:30", "end_time" => "10:45" } ])
    assert_equal [ "Pick a type for every row." ], result.errors
  end

  test "can schedule a shift with no blocks at all" do
    assert apply(blocks: []).ok?
    assert_equal 0, ScheduleBlock.count
  end

  # --- overnight shifts ---

  NIGHT_BLOCKS = [ { "category" => "break", "start_time" => "23:30", "end_time" => "23:45" },
                   { "category" => "lunch", "start_time" => "01:30", "end_time" => "02:30" } ].freeze

  test "an overnight shift with breaks on both sides of midnight saves" do
    result = apply(start: "22:00", finish: "06:00", blocks: NIGHT_BLOCKS)
    assert result.ok?, result.errors.to_sentence
    schedule = result.schedules.first
    assert schedule.overnight?
    assert_equal [ "Break 11:30 PM–11:45 PM", "Lunch 1:30 AM–2:30 AM" ], schedule.ordered_blocks.map { |b| "#{b.label} #{b.span_text}" }
  end

  test "overnight shifts can run on consecutive nights" do
    assert apply(dates: WEEK, start: "22:00", finish: "06:00", blocks: NIGHT_BLOCKS).ok?
    assert_equal 5, Schedule.count
  end

  test "an overnight shift can't run into the next day's shift" do
    apply(dates: [ MONDAY + 1 ], start: "05:00", finish: "13:00", blocks: [])
    result = apply(dates: [ MONDAY ], start: "22:00", finish: "06:00", blocks: [])
    assert_not result.ok?
    assert_match(/Alex Agent: the Mon Nov 2 shift \(10:00 PM–6:00 AM \+1\) runs into the Tue Nov 3 shift, which starts at 5:00 AM\./, result.errors.first)
    assert_equal 1, Schedule.count, "nothing was saved"
  end

  test "the same overlap is caught when the later day is added after the overnight shift" do
    apply(dates: [ MONDAY ], start: "22:00", finish: "06:00", blocks: [])
    result = apply(dates: [ MONDAY + 1 ], start: "05:00", finish: "13:00", blocks: [])
    assert_not result.ok?
    assert_equal 1, Schedule.count
  end

  test "an overnight shift may end exactly when the next shift starts" do
    apply(dates: [ MONDAY + 1 ], start: "06:00", finish: "14:00", blocks: [])
    assert apply(dates: [ MONDAY ], start: "22:00", finish: "06:00", blocks: []).ok?
  end

  test "replacing the next day's shift in the same apply doesn't trip over the old one" do
    apply(dates: [ MONDAY + 1 ], start: "05:00", finish: "13:00", blocks: [])
    result = apply(dates: [ MONDAY, MONDAY + 1 ], start: "22:00", finish: "06:00", blocks: NIGHT_BLOCKS)
    assert result.ok?, result.errors.to_sentence
  end

  test "changing a night shift back to a day shift and back again works" do
    apply(start: "22:00", finish: "06:00", blocks: NIGHT_BLOCKS)
    assert apply.ok?
    assert_not agent.schedules.first.overnight?
    assert apply(start: "21:00", finish: "05:00", blocks: NIGHT_BLOCKS).ok?
    assert agent.schedules.first.overnight?
    assert_equal 1, Schedule.count
  end
end
