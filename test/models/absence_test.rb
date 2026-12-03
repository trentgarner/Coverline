require "test_helper"

class AbsenceTest < ActiveSupport::TestCase
  def build(**attrs) = Absence.new({ user: users(:agent_a1), date: Date.new(2026, 11, 2), source: "manual" }.merge(attrs))

  test "an absence is one agent on one day, automatic or manual" do
    assert build.valid?
    assert build(source: "auto").valid?
    assert_not build(source: "robot").valid?
    assert_not build(date: nil).valid?
  end

  test "an agent can only be absent once on a day" do
    build.save!
    assert_not build.valid?
    assert build(date: Date.new(2026, 11, 3)).valid?
    assert build(user: users(:agent_a2)).valid?
  end

  test "the reason is optional, trimmed, and kept short" do
    assert_nil build(reason: "   ").tap(&:save!).reason
    assert_equal "Called out sick", build(date: Date.new(2026, 11, 3), reason: "  Called out sick ").tap(&:save!).reason
    assert_not build(date: Date.new(2026, 11, 4), reason: "x" * 201).valid?
  end

  test "auto and manual are told apart" do
    assert build(source: "auto").auto?
    assert build.manual?
  end

  test "removing an agent removes their absences and flags" do
    agent = users(:agent_a1)
    build.save!
    agent.flags.create!(kind: "long_break", occurred_at: Time.current, minutes: 20)
    assert_difference [ "Absence.count", "Flag.count" ], -1 do
      agent.destroy
    end
  end

  test "an absence keeps existing if the manager who made it is later removed" do
    manager = users(:manager_c)
    absence = build(created_by: manager).tap(&:save!)
    ActiveRecord::Base.connection.execute("DELETE FROM team_access WHERE user_id = #{manager.id}")
    manager.destroy
    assert_nil absence.reload.created_by_id
  end
end
