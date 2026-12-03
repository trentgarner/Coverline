require "test_helper"

class Flags::SyncTest < ActiveSupport::TestCase
  include AdherenceHelper

  setup do
    @user = users(:agent_a1)
    @day_start = at("00:00")
    @day_end = at("00:00", DATE + 1)
  end

  def found(kind, clock, minutes = 5, status_event_id: nil)
    Flags::Evaluator::Flag.new(kind: kind, occurred_at: at(clock).to_i, minutes: minutes, status_event_id: status_event_id)
  end

  def sync(*flags, user: @user) = Flags::Sync.call(user, flags, day_start: @day_start, day_end: @day_end)
  def saved = @user.flags.reload.order(:occurred_at, :kind).map { |f| [ f.kind, f.occurred_at, f.minutes ] }

  test "creates a row for each finding" do
    sync(found("late_login", "09:00", 7), found("long_break", "10:45", 20))
    assert_equal [ [ "late_login", at("09:00"), 7 ], [ "long_break", at("10:45"), 20 ] ], saved
  end

  test "syncing the same findings again changes nothing" do
    sync(found("late_login", "09:00", 7))
    assert_no_difference "Flag.count" do
      assert_no_changes -> { Flag.last.updated_at } do
        travel 1.minute do
          sync(found("late_login", "09:00", 7))
        end
      end
    end
  end

  test "a flag that is still growing gets its minutes updated, not duplicated" do
    sync(found("long_break", "10:45", 5))
    sync(found("long_break", "10:45", 12))
    assert_equal [ [ "long_break", at("10:45"), 12 ] ], saved
  end

  test "a flag that no longer applies is removed" do
    sync(found("late_login", "09:00", 7), found("long_break", "10:45", 20))
    sync(found("long_break", "10:45", 20))
    assert_equal [ "long_break" ], saved.map(&:first)
    sync
    assert_empty saved
  end

  test "a flag can be linked to the status event it came from" do
    event = @user.status_events.create!(status: statuses(:break), started_at: at("10:30"), source: "phone")
    sync(found("long_break", "10:45", 20, status_event_id: event.id))
    assert_equal event, @user.flags.sole.status_event
  end

  test "only that day's flags are touched" do
    other_day = @user.flags.create!(kind: "long_break", occurred_at: at("10:45", DATE - 1), minutes: 30)
    sync(found("late_login", "09:00", 7))
    sync
    assert_equal [ other_day ], @user.flags.reload.to_a
  end

  test "only that agent's flags are touched" do
    mine = users(:agent_a2)
    mine.flags.create!(kind: "long_break", occurred_at: at("10:45"), minutes: 30)
    sync
    assert_equal 1, mine.flags.count
  end

  test "every kind of flag is saved and updated the same way" do
    kinds = Flag::KINDS.map { |kind| found(kind, "10:00", 5) }
    sync(*kinds)
    assert_equal Flag::KINDS.sort, @user.flags.reload.pluck(:kind).sort
    sync(*kinds.map { |f| found(f.kind, "10:00", 9) })
    assert_equal [ 9 ], @user.flags.reload.pluck(:minutes).uniq
    assert_equal Flag::KINDS.size, @user.flags.count
  end

  test "the day is half open: a flag at exactly midnight belongs to the new day" do
    midnight = @user.flags.create!(kind: "long_break", occurred_at: @day_end, minutes: 20)
    sync                                                                          # nothing found for today
    assert Flag.exists?(midnight.id), "the next day's first second is not part of today"
    first_second = @user.flags.create!(kind: "long_lunch", occurred_at: @day_start, minutes: 70)
    sync
    assert_not Flag.exists?(first_second.id), "today's first second is part of today"
  end
end
