# Admin and Super User: who works when. A week grid, one agent's day (with copy to the rest of the
# week), bulk apply to many agents, and the organization's default break and lunch lengths.
class SchedulesController < ApplicationController
  MAX_DAYS = 92
  WEEKDAY_NAMES = %w[Sun Mon Tue Wed Thu Fri Sat].freeze

  after_action :verify_policy_scoped, only: %i[index bulk_new]

  def index
    authorize :schedule, :index?
    @monday = (parse_date(params[:week]) || Date.current).beginning_of_week
    @week = (@monday..(@monday + 6)).to_a
    @teams = policy_scope(Team).order(:name)
    @team = @teams.find_by(id: params[:team_id])
    @agents = agents_scope(@team)
    @schedules = Schedule.where(user_id: @agents.map(&:id), date: @week).includes(:blocks).group_by(&:user_id)
                         .transform_values { |list| list.index_by(&:date) }
    @lengths = current_user.organization.block_lengths
  end

  # One agent, one day.
  def day
    authorize :schedule, :update?
    load_day
    @copy_dates = []
    @form = helpers.schedule_form_values(@schedule)
  end

  def save_day
    authorize :schedule, :update?
    load_day
    copy_dates = Array(params[:copy_dates]).filter_map { |d| parse_date(d) }.first(MAX_DAYS)
    dates = ([ @date ] + copy_dates).uniq
    result = Schedules::Apply.call(users: [ @user ], dates: dates, shift_start: params[:shift_start], shift_end: params[:shift_end], blocks: block_rows)
    if result.ok?
      AuditLog.record!(current_user, "scheduled", @user, audit_details(result.schedules, dates))
      redirect_to schedules_path(week: @date, team_id: @user.team_id), notice: saved_message(@user.full_name, dates)
    else
      @copy_dates = copy_dates
      @errors = result.errors
      @form = helpers.submitted_form_values
      render :day, status: :unprocessable_entity
    end
  end

  def clear_day
    authorize :schedule, :destroy?
    load_day
    if @schedule
      @schedule.destroy!
      AuditLog.record!(current_user, "schedule_cleared", @user, "day" => @date.iso8601, "was" => @schedule.shift_text)
    end
    redirect_to schedules_path(week: @date, team_id: @user.team_id), notice: "#{@user.full_name}'s #{@date.strftime('%a %b %-d')} schedule cleared."
  end

  def bulk_new
    authorize :schedule, :create?
    load_bulk_choices
    monday = (parse_date(params[:week]) || Date.current).beginning_of_week
    @from = monday
    @to = monday + 4
    @weekdays = [ 1, 2, 3, 4, 5 ]
    @selected_ids = params[:team_id].present? ? @agents.select { |a| a.team_id.to_s == params[:team_id] }.map(&:id) : []
    @form = helpers.schedule_form_values(nil)
  end

  def bulk_create
    authorize :schedule, :create?
    load_bulk_choices
    @from = parse_date(params[:from])
    @to = parse_date(params[:to])
    @weekdays = Array(params[:weekdays]).map(&:to_i).select { |d| (0..6).cover?(d) }
    @selected_ids = Array(params[:user_ids]).map(&:to_i)
    dates = bulk_dates
    users = @agents.select { |a| @selected_ids.include?(a.id) }
    result = if dates.nil?
      Schedules::Apply::Result.new([], [ "Choose a start and end date (at most #{MAX_DAYS} days apart), then at least one weekday." ])
    else
      Schedules::Apply.call(users: users, dates: dates, shift_start: params[:shift_start], shift_end: params[:shift_end], blocks: block_rows)
    end
    if result.ok?
      AuditLog.record!(current_user, "scheduled", nil, audit_details(result.schedules, dates).merge("agents" => "#{users.size} agents"))
      redirect_to schedules_path(week: dates.first, team_id: users.map(&:team_id).uniq.then { |ids| ids.one? ? ids.first : nil }),
                  notice: "Scheduled #{helpers.pluralize(users.size, 'agent')} on #{helpers.pluralize(dates.size, 'day')}."
    else
      @errors = result.errors
      @from ||= Date.current.beginning_of_week
      @to ||= @from + 4
      @form = helpers.submitted_form_values
      render :bulk_new, status: :unprocessable_entity
    end
  end

  def block_lengths
    authorize :schedule, :update_defaults?
    org = current_user.organization
    before = org.block_lengths
    if org.update_block_lengths(break_minutes: params[:break_minutes], lunch_minutes: params[:lunch_minutes])
      changes = org.block_lengths.select { |kind, minutes| minutes != before[kind] }.to_h { |kind, minutes| [ "#{kind}_minutes", [ before[kind], minutes ] ] }
      AuditLog.record!(current_user, "updated", org, changes) if changes.any?
      redirect_to schedules_path(week: params[:week], team_id: params[:team_id].presence), notice: "Default break and lunch lengths saved."
    else
      redirect_to schedules_path(week: params[:week], team_id: params[:team_id].presence), alert: org.errors.full_messages.to_sentence
    end
  end

  private

  # People who can be scheduled: the organization's active agents, optionally one team.
  def agents_scope(team = nil)
    agents = policy_scope(User).agent.active.left_joins(:team).includes(:team)
                               .order(Arel.sql("teams.name NULLS LAST"), :last_name, :first_name)
    team ? agents.where(team_id: team.id) : agents
  end

  def load_day
    @user = policy_scope(User).agent.active.find(params[:user_id])
    @date = parse_date(params[:date]) || raise(ActionController::BadRequest, "A date is required")
    @schedule = @user.schedules.includes(:blocks).find_by(date: @date)
  end

  def load_bulk_choices
    @agents = agents_scope.to_a
    @by_team = @agents.group_by { |a| a.team&.name || "No team" }
    @lengths = current_user.organization.block_lengths
  end

  # The days between from and to that fall on a chosen weekday, or nil if the range isn't usable.
  def bulk_dates
    return nil unless @from && @to && @to >= @from && (@to - @from) < MAX_DAYS
    dates = (@from..@to).select { |d| @weekdays.include?(d.wday) }
    dates.presence
  end

  def block_rows = params.permit(blocks: %i[category start_time end_time full_day]).fetch(:blocks, {}).values

  def parse_date(value)
    Date.iso8601(value.to_s)
  rescue Date::Error
    nil
  end

  def saved_message(name, dates)
    dates.one? ? "#{name}'s #{dates.first.strftime('%a %b %-d')} schedule saved." : "#{name}'s schedule saved for #{dates.size} days."
  end

  def audit_details(schedules, dates)
    sample = schedules.first
    { "days" => dates.map { |d| d.strftime("%a %b %-d") }, "shift" => sample&.shift_text,
      "blocks" => sample&.ordered_blocks&.map { |b| "#{b.label} #{b.span_text}" } || [] }
  end
end
