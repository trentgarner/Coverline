# Daily schedules (shifts, breaks, lunches, PTO and VTO). Only admins and Super Users see the schedule
# screens or change anything; managers and agents see schedules through the board.
# record is :schedule.
class SchedulePolicy < ApplicationPolicy
  def index? = user.admin_or_above?
  def create? = user.admin_or_above?
  def update? = user.admin_or_above?
  def destroy? = user.admin_or_above?

  # The organization's default break and lunch lengths.
  def update_defaults? = user.admin_or_above?
end
