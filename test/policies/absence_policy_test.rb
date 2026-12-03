require "test_helper"

# Marking an agent absent: managers for agents on their own teams, admins and Super Users for the organization.
class AbsencePolicyTest < ActiveSupport::TestCase
  def can?(user, target, action = :create?) = AbsencePolicy.new(user, target).public_send(action)

  test "agents can't mark anyone absent, not even themselves" do
    assert_not can?(agent, users(:agent_a2))
    assert_not can?(agent, agent)
  end

  test "a manager can for agents on the teams they were granted, and no others" do
    maya = users(:manager_ab)                                    # Teams A and B
    assert can?(maya, users(:agent_a1))
    assert can?(maya, users(:agent_b1))
    assert_not can?(maya, users(:agent_c1))
    marco = users(:manager_c)                                    # Team C
    assert can?(marco, users(:agent_c1))
    assert_not can?(marco, users(:agent_a1))
  end

  test "admins and Super Users can for anyone in their organization, not for other organizations" do
    [ admin, super_user, users(:second_admin) ].each do |user|
      assert can?(user, users(:agent_a1)), user.role
      assert can?(user, users(:agent_c1))
      assert_not can?(user, users(:other_agent))
    end
    assert can?(users(:other_admin), users(:other_agent))
  end

  test "only active agents can be marked: not managers, admins, or deactivated agents" do
    assert_not can?(admin, users(:manager_ab))
    assert_not can?(super_user, admin)
    assert_not can?(admin, users(:inactive_agent))
  end

  test "taking an absence off follows the same rule" do
    assert can?(users(:manager_ab), users(:agent_a1), :destroy?)
    assert_not can?(users(:manager_ab), users(:agent_c1), :destroy?)
    assert_not can?(agent, users(:agent_a1), :destroy?)
  end
end
