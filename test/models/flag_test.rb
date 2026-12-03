require "test_helper"

class FlagTest < ActiveSupport::TestCase
  test "only the known kinds are accepted" do
    Flag::KINDS.each { |kind| assert Flag.new(user: users(:agent_a1), kind: kind, occurred_at: Time.current).valid?, kind }
    assert_not Flag.new(user: users(:agent_a1), kind: "tardy", occurred_at: Time.current).valid?
    assert_not Flag.new(user: users(:agent_a1), kind: "long_break").valid?
  end

  test "the same kind can't be recorded twice for the same moment" do
    at = Time.utc(2026, 11, 2, 16)
    Flag.create!(user: users(:agent_a1), kind: "long_break", occurred_at: at)
    assert_raises(ActiveRecord::RecordNotUnique) { Flag.create!(user: users(:agent_a1), kind: "long_break", occurred_at: at) }
    assert Flag.create!(user: users(:agent_a1), kind: "long_lunch", occurred_at: at)
  end

  test "between finds a day's flags" do
    inside = Flag.create!(user: users(:agent_a1), kind: "long_break", occurred_at: Time.utc(2026, 11, 2, 16))
    Flag.create!(user: users(:agent_a1), kind: "long_break", occurred_at: Time.utc(2026, 11, 3, 16))
    assert_equal [ inside ], Flag.between(Time.utc(2026, 11, 2), Time.utc(2026, 11, 3)).to_a
  end
end
