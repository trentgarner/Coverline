# Marking an agent absent (and taking a manual absence back off). record is the agent. Managers may do it for the agents
# on teams they've been granted, admins and Super Users for anyone in the organization; agents can't.
class AbsencePolicy < ApplicationPolicy
  def create? = manage?
  def destroy? = manage?

  private

  def manage?
    return false unless record.is_a?(User) && record.agent? && record.active?
    return record.organization_id == user.organization_id if user.admin_or_above?
    user.manager? && record.team_id.present? && user.accessible_teams.exists?(id: record.team_id)
  end
end
