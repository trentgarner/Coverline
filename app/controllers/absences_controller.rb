# Marking an agent absent, ahead of time or after the fact, with an optional reason (plan section 6). Managers can do
# it for agents on their own teams; admins and Super Users for anyone. Automatic absences (nobody logged in by the
# threshold) are made by the system and clear themselves when the agent logs in, so only manual ones are removed here.
class AbsencesController < ApplicationController
  RANGE = 366 # days either side of today

  before_action :set_agent

  def create
    authorize @agent, :create?, policy_class: AbsencePolicy
    date = params[:date].present? ? parse_date(params[:date]) : Time.zone.today
    return back("That isn't a valid date.", alert: true) unless date
    return back("Pick a date within a year of today.", alert: true) unless (date - Time.zone.today).abs <= RANGE

    absence = @agent.absences.find_or_initialize_by(date: date)
    return back("#{@agent.full_name} is already marked absent on #{date.strftime('%b %-d')}.", alert: true) if absence.persisted? && absence.manual?

    was_automatic = absence.persisted?
    absence.assign_attributes(source: "manual", reason: params[:reason], created_by: current_user)
    if absence.save
      AuditLog.record!(current_user, "marked_absent", @agent, { "day" => date.iso8601, "reason" => absence.reason }.compact)
      refresh(date)
      back("#{@agent.full_name} marked absent on #{date.strftime('%b %-d')}#{' (it was automatic)' if was_automatic}.")
    else
      back(absence.errors.full_messages.to_sentence, alert: true)
    end
  end

  def destroy
    authorize @agent, :destroy?, policy_class: AbsencePolicy
    absence = @agent.absences.find(params[:id])
    return back("Automatic absences clear themselves when the agent logs in.", alert: true) if absence.auto?

    absence.destroy!
    AuditLog.record!(current_user, "absence_removed", @agent, "day" => absence.date.iso8601)
    refresh(absence.date)
    back("Absence on #{absence.date.strftime('%b %-d')} removed.")
  end

  private

  def set_agent = (@agent = policy_scope(User).find(params[:agent_id]))

  def parse_date(value)
    Date.iso8601(value.to_s)
  rescue Date::Error
    nil
  end

  # Today's absence changes the numbers, so open boards recalculate that agent.
  def refresh(date) = (Board::Broadcaster.status_changed(@agent) if date == Time.zone.today)

  def back(message, alert: false)
    redirect_to agent_path(@agent), (alert ? { alert: message } : { notice: message })
  end
end
