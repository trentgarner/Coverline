# Admin and Super User: the targets and grace periods the board holds agents to (plan sections 6 and 7).
class SettingsController < ApplicationController
  def show
    authorize :organization, :update_targets?
    @organization = current_user.organization
    @form = form_values(@organization.targets)
  end

  def update
    authorize :organization, :update_targets?
    @organization = current_user.organization
    before = @organization.targets.to_h
    if @organization.update_targets(settings_params)
      after = @organization.targets.to_h
      changes = before.except(*before.keys.select { |key| before[key] == after[key] }).to_h { |key, value| [ key.to_s, [ value, after[key] ] ] }
      AuditLog.record!(current_user, "updated", @organization, changes) if changes.any?
      Board::Broadcaster.refresh_organization(@organization)                       # every row recalculated against the new targets
      Board::Broadcaster.roster_changed(@organization, @organization.teams.to_a)   # and open boards reload, so the targets shown on them are current
      redirect_to settings_path, notice: "Targets saved."
    else
      @form = settings_params.to_h.symbolize_keys
      render :show, status: :unprocessable_entity
    end
  end

  # The company time zone. Everyone (agents can work from anywhere) is scheduled and measured in it.
  def time_zone
    authorize :organization, :update_time_zone?
    @organization = current_user.organization
    before = @organization.timezone
    if @organization.update_time_zone(params[:time_zone])
      AuditLog.record!(current_user, "updated", @organization, "timezone" => [ before, @organization.timezone ]) if before != @organization.timezone
      Board::Broadcaster.refresh_organization(@organization)
      Board::Broadcaster.roster_changed(@organization, @organization.teams.to_a)
      redirect_to settings_path, notice: "The company time zone is now #{@organization.time_zone_label}."
    else
      @form = form_values(@organization.targets)
      render :show, status: :unprocessable_entity
    end
  end

  private

  def settings_params
    params.permit(:tst_hours, :cft_percent, :late_grace_minutes, :early_leave_grace_minutes, :absence_after_minutes, :out_of_adherence_grace_minutes)
  end

  def form_values(targets)
    hours = targets.tst_minutes / 60.0
    targets.to_h.merge(tst_hours: hours == hours.to_i ? hours.to_i : hours.round(2))
  end
end
