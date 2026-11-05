require "test_helper"

class ScheduleTest < ActiveSupport::TestCase
  def build(shift: %w[09:00 17:30], blocks: [])
    schedule = Schedule.new(user: agent, date: Date.new(2026, 11, 2), shift_start: shift[0], shift_end: shift[1])
    blocks.each { |category, from, to| schedule.blocks.build(category: category, start_time: from, end_time: to) }
    schedule
  end

  test "a shift with breaks and lunch inside it is valid" do
    schedule = build(blocks: [ [ "break", "10:30", "10:45" ], [ "lunch", "12:00", "13:00" ], [ "break", "15:00", "15:15" ] ])
    assert schedule.save, schedule.errors.full_messages.to_sentence
    assert_equal 3, schedule.reload.blocks.size
    assert_equal "9:00 AM–5:30 PM", schedule.shift_text
  end

  test "times are wall-clock times whatever zone the request is in" do
    Time.use_zone("Pacific/Auckland") { build(blocks: [ [ "lunch", "12:00", "13:00" ] ]).save! }
    Time.use_zone("UTC") do
      saved = Schedule.find_by!(user: agent)
      assert_equal "9:00 AM–5:30 PM", saved.shift_text
      assert_equal "12:00 PM–1:00 PM", saved.blocks.first.span_text
    end
  end

  test "a shift can't start and end at the same time" do
    assert_includes build(shift: %w[09:00 09:00]).tap(&:valid?).errors.full_messages, "The shift needs a start and an end that are different times."
  end

  test "a shift that ends earlier on the clock than it starts is an overnight shift" do
    schedule = build(shift: %w[22:00 06:00], blocks: [ [ "break", "23:30", "23:45" ], [ "lunch", "01:00", "02:00" ], [ "break", "04:00", "04:15" ] ])
    assert schedule.overnight?
    assert schedule.save, schedule.errors.full_messages.to_sentence
    assert_equal "10:00 PM–6:00 AM +1", schedule.shift_text
    assert_not build.overnight?
    assert_equal "9:00 AM–5:30 PM", build.shift_text
  end

  test "an overnight shift's blocks are listed in the order they happen, not clock order" do
    schedule = build(shift: %w[22:00 06:00], blocks: [ [ "lunch", "01:00", "02:00" ], [ "break", "23:30", "23:45" ], [ "break", "04:00", "04:15" ] ])
    schedule.save!
    assert_equal [ "11:30 PM", "1:00 AM", "4:00 AM" ], schedule.reload.ordered_blocks.map { |b| ScheduleBlock.clock(b.start_time) }
  end

  test "a block can cross midnight inside an overnight shift" do
    schedule = build(shift: %w[22:00 06:00], blocks: [ [ "break", "23:50", "00:05" ] ])
    assert schedule.save, schedule.errors.full_messages.to_sentence
    assert_equal 15, schedule.blocks.first.minutes
  end

  test "blocks in an overnight shift must still sit inside it" do
    schedule = build(shift: %w[22:00 06:00], blocks: [ [ "break", "21:00", "21:15" ], [ "lunch", "05:30", "06:30" ], [ "break", "10:00", "10:15" ] ])
    assert_not schedule.valid?
    assert_includes schedule.errors.full_messages, "Break 9:00 PM–9:15 PM falls outside the shift."
    assert_includes schedule.errors.full_messages, "Lunch 5:30 AM–6:30 AM falls outside the shift."
    assert_includes schedule.errors.full_messages, "Break 10:00 AM–10:15 AM falls outside the shift."
  end

  test "blocks in an overnight shift can't overlap, even across midnight" do
    schedule = build(shift: %w[22:00 06:00], blocks: [ [ "lunch", "23:30", "00:30" ], [ "break", "00:15", "00:30" ] ])
    assert_not schedule.valid?
    assert_includes schedule.errors.full_messages, "Lunch 11:30 PM–12:30 AM overlaps Break 12:15 AM–12:30 AM."
  end

  test "a full day of PTO on an overnight shift spans the whole shift" do
    schedule = build(shift: %w[22:00 06:00], blocks: [ [ "pto", "22:00", "06:00" ] ])
    assert schedule.save, schedule.errors.full_messages.to_sentence
    assert schedule.blocks.first.full_day?
    assert_equal 480, schedule.blocks.first.minutes
  end

  test "a shift needs both times" do
    schedule = build(shift: [ nil, "17:00" ])
    assert_not schedule.valid?
    assert_includes schedule.errors.full_messages, "Enter when the shift starts and ends."
  end

  test "blocks must sit inside the shift" do
    schedule = build(blocks: [ [ "break", "08:45", "09:00" ], [ "lunch", "17:00", "18:00" ] ])
    assert_not schedule.valid?
    assert_includes schedule.errors.full_messages, "Break 8:45 AM–9:00 AM falls outside the shift."
    assert_includes schedule.errors.full_messages, "Lunch 5:00 PM–6:00 PM falls outside the shift."
  end

  test "blocks cannot overlap" do
    schedule = build(blocks: [ [ "break", "10:00", "10:30" ], [ "lunch", "10:15", "11:15" ] ])
    assert_not schedule.valid?
    assert_includes schedule.errors.full_messages, "Break 10:00 AM–10:30 AM overlaps Lunch 10:15 AM–11:15 AM."
  end

  test "blocks that touch end to end are fine" do
    assert build(blocks: [ [ "break", "10:00", "10:15" ], [ "meeting", "10:15", "11:00" ] ]).valid?
  end

  test "a block must end after it starts and have a known type" do
    schedule = build(blocks: [ [ "break", "10:15", "10:00" ], [ "nap", "11:00", "11:15" ] ])
    assert_not schedule.valid?
    assert_includes schedule.errors.full_messages, "Break 10:15 AM–10:00 AM must end after it starts."
    assert_includes schedule.errors.full_messages, "Pick a type for every row."
  end

  test "a block missing a time is reported" do
    schedule = build(blocks: [ [ "lunch", "12:00", nil ] ])
    assert_not schedule.valid?
    assert_includes schedule.errors.full_messages, "Lunch needs a start and an end time."
  end

  test "an agent has one schedule per day" do
    build.save!
    assert_not build.valid?
    assert Schedule.new(user: agent, date: Date.new(2026, 11, 3), shift_start: "09:00", shift_end: "17:00").valid?
  end

  test "PTO and VTO are time off; a block spanning the shift is a full day" do
    schedule = build(blocks: [ [ "pto", "09:00", "17:30" ] ])
    schedule.save!
    block = schedule.blocks.first
    assert block.time_off?
    assert block.full_day?
    assert_equal 510, block.minutes

    partial = build.tap { |s| s.date = Date.new(2026, 11, 3); s.blocks.build(category: "vto", start_time: "15:30", end_time: "17:30") }
    partial.save!
    assert partial.blocks.first.time_off?
    assert_not partial.blocks.first.full_day?
    assert_equal 120, partial.blocks.first.minutes
  end

  test "the database refuses a shift or block with no length" do
    schedule = build(blocks: [ [ "break", "10:30", "10:45" ] ])
    schedule.save!
    assert_raises(ActiveRecord::StatementInvalid) { schedule.update_columns(shift_end: "09:00") }
    assert_raises(ActiveRecord::StatementInvalid) { schedule.blocks.first.update_columns(end_time: "10:30") }
  end

  test "deleting a schedule removes its blocks; deleting an agent removes their schedules" do
    schedule = build(blocks: [ [ "break", "10:30", "10:45" ] ])
    schedule.save!
    assert_difference [ "Schedule.count", "ScheduleBlock.count" ], -1 do
      schedule.destroy
    end
    build(blocks: [ [ "break", "10:30", "10:45" ] ]).save!
    assert_difference "Schedule.count", -1 do
      agent.destroy
    end
  end
end
