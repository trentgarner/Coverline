require "test_helper"

class SchedulesTest < ActionDispatch::IntegrationTest
  MONDAY = Date.new(2026, 11, 2)
  BLOCKS = { "0" => { category: "break", start_time: "10:30", end_time: "10:45" },
             "1" => { category: "lunch", start_time: "12:00", end_time: "13:00" } }.freeze

  def day_params(overrides = {})
    { user_id: agent.id, date: MONDAY.iso8601, shift_start: "09:00", shift_end: "17:30", blocks: BLOCKS }.merge(overrides)
  end

  def bulk_params(user_ids, overrides = {})
    { user_ids: user_ids, from: MONDAY.iso8601, to: (MONDAY + 4).iso8601, weekdays: %w[1 2 3 4 5],
      shift_start: "09:00", shift_end: "17:30", blocks: BLOCKS }.merge(overrides)
  end

  # --- who can see and change schedules ---

  test "agents and managers can't open or change schedules" do
    [ agent, manager ].each do |user|
      sign_in_as user
      get schedules_path
      assert_redirected_to root_path, "index for #{user.role}"
      get schedule_day_path(user_id: agent.id, date: MONDAY)
      assert_redirected_to root_path
      patch schedule_day_path, params: day_params
      assert_redirected_to root_path
      get bulk_schedules_path
      assert_redirected_to root_path
      post bulk_schedules_path, params: bulk_params([ agent.id ])
      assert_redirected_to root_path
      patch block_lengths_schedules_path, params: { break_minutes: 5, lunch_minutes: 30 }
      assert_redirected_to root_path
      delete schedule_day_path(user_id: agent.id, date: MONDAY)
      assert_redirected_to root_path
    end
    assert_equal 0, Schedule.count
    assert_equal({ "break" => 15, "lunch" => 60 }, organizations(:summit).reload.block_lengths)
  end

  test "managers and agents don't see the Schedules link; admins and super users do" do
    sign_in_as manager
    get root_path
    assert_select "nav a", text: "Schedules", count: 0
    sign_out
    [ admin, super_user ].each do |user|
      sign_in_as user
      get schedules_path
      assert_response :success
      assert_select "nav a", text: "Schedules"
      sign_out
    end
  end

  # --- the week grid ---

  test "the week grid shows each agent's shift and blocks for the week" do
    Schedules::Apply.call(users: [ agent ], dates: [ MONDAY ], shift_start: "09:00", shift_end: "17:30", blocks: BLOCKS.values)
    Schedules::Apply.call(users: [ agent ], dates: [ MONDAY + 1 ], shift_start: "09:00", shift_end: "17:30",
                          blocks: [ { category: "pto", full_day: "1" } ])
    Schedules::Apply.call(users: [ agent ], dates: [ MONDAY + 2 ], shift_start: "09:00", shift_end: "17:30",
                          blocks: [ { category: "vto", start_time: "15:30", end_time: "17:30" } ])
    sign_in_as admin
    get schedules_path(week: "2026-11-04")   # any day in the week shows that week
    assert_response :success
    assert_select "#week-label", text: "Nov 2 – Nov 8, 2026"
    assert_select "#schedule-grid tbody tr", count: 4   # the active agents on all teams, none from the other org
    assert_select "tr[data-user-id='#{agent.id}'] td[data-date='2026-11-02']", text: /9:00 AM–5:30 PM/ do
      assert_select ".badge", text: "Break 10:30am"
      assert_select ".badge", text: "Lunch 12:00pm"
    end
    assert_select "tr[data-user-id='#{agent.id}'] td[data-date='2026-11-03'] .badge", text: "PTO full day"
    assert_select "tr[data-user-id='#{agent.id}'] td[data-date='2026-11-04'] .badge", text: "VTO 3:30pm–5:30pm"
    assert_select "tr[data-user-id='#{agent.id}'] td[data-date='2026-11-05']", text: /\+ add/
    assert_select "#schedule-grid", text: /Otto Outsider/, count: 0
    assert_not_includes response.body, users(:inactive_agent).full_name
  end

  test "the grid can be narrowed to one team and paged by week" do
    sign_in_as admin
    get schedules_path(week: "2026-11-02", team_id: teams(:team_a).id)
    assert_select "#schedule-grid tbody tr", count: 2
    assert_select "a[href=?]", schedules_path(week: "2026-11-09", team_id: teams(:team_a).id)
    assert_select "a[href=?]", schedules_path(week: "2026-10-26", team_id: teams(:team_a).id)
  end

  test "a team from another organization is ignored" do
    sign_in_as admin
    get schedules_path(team_id: teams(:other_team).id)
    assert_response :success
    assert_select "#schedule-grid tbody tr", count: 4
  end

  test "a garbage week falls back to this week" do
    sign_in_as admin
    get schedules_path(week: "banana")
    assert_response :success
  end

  # --- one agent's day ---

  test "an admin schedules one agent's day, and it is audited" do
    sign_in_as admin
    get schedule_day_path(user_id: agent.id, date: MONDAY)
    assert_response :success
    assert_select "h1", text: agent.full_name
    assert_select "#day-form"

    assert_difference [ "Schedule.count" ], 1 do
      patch schedule_day_path, params: day_params
    end
    assert_redirected_to schedules_path(week: MONDAY, team_id: agent.team_id)
    schedule = agent.schedules.find_by!(date: MONDAY)
    assert_equal "9:00 AM–5:30 PM", schedule.shift_text
    assert_equal %w[break lunch], schedule.blocks.map(&:category)

    log = AuditLog.where(action: "scheduled").last
    assert_equal [ admin, agent.full_name ], [ log.user, log.target_label ]
    assert_equal [ "Mon Nov 2" ], log.details["days"]
    assert_equal "9:00 AM–5:30 PM", log.details["shift"]
    assert_equal [ "Break 10:30 AM–10:45 AM", "Lunch 12:00 PM–1:00 PM" ], log.details["blocks"]
  end

  test "the day form shows what's already scheduled" do
    Schedules::Apply.call(users: [ agent ], dates: [ MONDAY ], shift_start: "09:00", shift_end: "17:30", blocks: BLOCKS.values)
    sign_in_as admin
    get schedule_day_path(user_id: agent.id, date: MONDAY)
    assert_select "input#shift_start[value='09:00']"
    assert_select "input#shift_end[value='17:30']"
    assert_select "#block-rows .block-row", count: 2
    assert_select "#block-rows input[name='blocks[1][start_time]'][value='12:00']"
    assert_select "#block-rows select[name='blocks[0][category]'] option[selected][value='break']"
    assert_select "input[value='Save schedule']"
    assert_select "button", text: "Clear this day"
  end

  test "the form carries the organization's default break and lunch lengths" do
    organizations(:summit).update_block_lengths(break_minutes: 10, lunch_minutes: 45)
    sign_in_as admin
    get schedule_day_path(user_id: agent.id, date: MONDAY)
    lengths = css_select("#day-form").first["data-schedule-form-lengths-value"]
    assert_equal({ "break" => 10, "lunch" => 45 }, JSON.parse(lengths))
  end

  test "copy to rest of week schedules the other days too" do
    sign_in_as admin
    dates = (1..4).map { |i| (MONDAY + i).iso8601 }
    patch schedule_day_path, params: day_params(copy_dates: dates)
    assert_equal (0..4).map { |i| MONDAY + i }, agent.schedules.order(:date).pluck(:date)
    assert agent.schedules.all? { |s| s.blocks.size == 2 && s.shift_text == "9:00 AM–5:30 PM" }
    assert_equal (0..4).map { |i| (MONDAY + i).strftime("%a %b %-d") }, AuditLog.where(action: "scheduled").last.details["days"]
  end

  test "saving a day replaces its blocks" do
    sign_in_as admin
    patch schedule_day_path, params: day_params
    patch schedule_day_path, params: day_params(blocks: { "0" => { category: "meeting", start_time: "14:00", end_time: "15:00" } })
    assert_equal %w[meeting], agent.schedules.find_by!(date: MONDAY).blocks.map(&:category)
    assert_equal 1, ScheduleBlock.count
  end

  test "PTO by the hour and a full day of VTO both save" do
    sign_in_as admin
    patch schedule_day_path, params: day_params(blocks: { "0" => { category: "pto", start_time: "13:00", end_time: "15:00" } })
    pto = agent.schedules.find_by!(date: MONDAY).blocks.first
    assert_equal [ "pto", 120, false ], [ pto.category, pto.minutes, pto.full_day? ]

    patch schedule_day_path, params: day_params(date: (MONDAY + 1).iso8601, blocks: { "0" => { category: "vto", full_day: "1" }, "1" => BLOCKS["0"] })
    vto = agent.schedules.find_by!(date: MONDAY + 1).blocks
    assert_equal [ [ "vto", true ] ], vto.map { |b| [ b.category, b.full_day? ] }
  end

  test "a bad shift shows the problems and keeps what was typed" do
    sign_in_as admin
    assert_no_difference "Schedule.count" do
      patch schedule_day_path, params: day_params(blocks: { "0" => { category: "lunch", start_time: "17:00", end_time: "18:00" } }, copy_dates: [ (MONDAY + 1).iso8601 ])
    end
    assert_response :unprocessable_entity
    assert_select "#schedule-errors li", text: "Lunch 5:00 PM–6:00 PM falls outside the shift."
    assert_select "input#shift_start[value='09:00']"
    assert_select "input[name='blocks[0][start_time]'][value='17:00']"
    assert_select "input#copy_2026-11-03[checked]"
  end

  test "clearing a day removes it and is audited" do
    sign_in_as admin
    patch schedule_day_path, params: day_params
    assert_difference "Schedule.count", -1 do
      assert_difference("ScheduleBlock.count", -2) { delete schedule_day_path(user_id: agent.id, date: MONDAY) }
    end
    assert_redirected_to schedules_path(week: MONDAY, team_id: agent.team_id)
    assert_equal "schedule_cleared", AuditLog.last.action
    delete schedule_day_path(user_id: agent.id, date: MONDAY)   # already empty: still fine
    assert_response :redirect
  end

  test "someone in another organization, a manager, or an inactive agent can't be scheduled" do
    sign_in_as admin
    [ users(:other_agent), manager, users(:inactive_agent) ].each do |user|
      get schedule_day_path(user_id: user.id, date: MONDAY)
      assert_response :not_found, user.full_name
      patch schedule_day_path, params: day_params(user_id: user.id)
      assert_response :not_found
    end
    assert_equal 0, Schedule.count
  end

  test "a missing or bad date is a bad request" do
    sign_in_as admin
    get schedule_day_path(user_id: agent.id, date: "nope")
    assert_response :bad_request
  end

  # --- bulk apply ---

  test "bulk apply: the Done-when, a full team of 25 scheduled for a week in one go" do
    team = teams(:team_a)
    25.times do |i|
      User.create!(organization: organizations(:summit), team: team, first_name: "Bulk#{i}", last_name: "Agent",
                   email_address: "bulk#{i}@example.com", password: "password123")
    end
    ids = team.users.agent.active.pluck(:id)
    assert_equal 27, ids.size

    sign_in_as admin
    get bulk_schedules_path(week: MONDAY, team_id: team.id)
    assert_response :success
    assert_select "#bulk-agents input[name='user_ids[]'][checked]", count: 27   # the team is pre-ticked

    assert_difference [ "Schedule.count" ], 27 * 5 do
      post bulk_schedules_path, params: bulk_params(ids)
    end
    assert_equal 27 * 5 * 2, ScheduleBlock.count
    assert_redirected_to schedules_path(week: MONDAY, team_id: team.id)
    assert_equal "Scheduled 27 agents on 5 days.", flash[:notice]

    log = AuditLog.where(action: "scheduled").last
    assert_nil log.target_label
    assert_equal [ "27 agents", [ "Mon Nov 2", "Tue Nov 3", "Wed Nov 4", "Thu Nov 5", "Fri Nov 6" ] ], [ log.details["agents"], log.details["days"] ]
  end

  test "bulk apply only schedules the weekdays you tick, across weeks" do
    sign_in_as admin
    post bulk_schedules_path, params: bulk_params([ agent.id ], to: (MONDAY + 13).iso8601, weekdays: %w[1 3])
    assert_equal [ MONDAY, MONDAY + 2, MONDAY + 7, MONDAY + 9 ], agent.schedules.order(:date).pluck(:date)
  end

  test "bulk apply with nothing chosen explains what's missing and saves nothing" do
    sign_in_as admin
    post bulk_schedules_path, params: bulk_params([])
    assert_response :unprocessable_entity
    assert_select "#schedule-errors li", text: "Choose at least one agent."
    post bulk_schedules_path, params: bulk_params([ agent.id ], weekdays: [])
    assert_response :unprocessable_entity
    assert_select "#schedule-errors li", text: /Choose a start and end date/
    post bulk_schedules_path, params: bulk_params([ agent.id ], from: MONDAY.iso8601, to: (MONDAY - 1).iso8601)
    assert_response :unprocessable_entity
    post bulk_schedules_path, params: bulk_params([ agent.id ], to: (MONDAY + 400).iso8601)
    assert_response :unprocessable_entity
    assert_equal 0, Schedule.count
  end

  test "bulk apply with a bad block saves nothing and keeps the form filled in" do
    sign_in_as admin
    post bulk_schedules_path, params: bulk_params([ agent.id, users(:agent_a2).id ], blocks: { "0" => { category: "break", start_time: "08:00", end_time: "08:15" } })
    assert_response :unprocessable_entity
    assert_select "#schedule-errors li", text: "Break 8:00 AM–8:15 AM falls outside the shift."
    assert_select "#bulk-agents input[name='user_ids[]'][checked]", count: 2
    assert_select "input#from[value='2026-11-02']"
    assert_equal 0, Schedule.count
  end

  test "bulk apply ignores people outside the organization, inactive agents and managers" do
    sign_in_as admin
    post bulk_schedules_path, params: bulk_params([ users(:other_agent).id, users(:inactive_agent).id, manager.id, agent.id ])
    assert_equal [ agent.id ], Schedule.distinct.pluck(:user_id)
  end

  # --- default break and lunch lengths ---

  test "an admin changes the default break and lunch lengths, audited" do
    sign_in_as admin
    patch block_lengths_schedules_path, params: { break_minutes: "10", lunch_minutes: "45", week: "2026-11-02" }
    assert_redirected_to schedules_path(week: "2026-11-02")
    assert_equal({ "break" => 10, "lunch" => 45 }, organizations(:summit).reload.block_lengths)
    log = AuditLog.where(action: "updated", target_type: "Organization").last
    assert_equal({ "break_minutes" => [ 15, 10 ], "lunch_minutes" => [ 60, 45 ] }, log.changes_hash)
    follow_redirect!
    assert_select "#block-lengths input#break_minutes[value='10']"
    assert_select "#block-lengths input#lunch_minutes[value='45']"
  end

  test "default lengths only apply to the organization that set them" do
    sign_in_as users(:other_admin)
    patch block_lengths_schedules_path, params: { break_minutes: "5", lunch_minutes: "20" }
    assert_equal({ "break" => 15, "lunch" => 60 }, organizations(:summit).reload.block_lengths)
    assert_equal({ "break" => 5, "lunch" => 20 }, organizations(:other).reload.block_lengths)
  end

  test "nonsense default lengths are refused" do
    sign_in_as admin
    [ [ "0", "60" ], [ "15", "-5" ], [ "abc", "60" ], [ "15", "" ], [ "15", "241" ], [ "1.5", "60" ] ].each do |brk, lunch|
      patch block_lengths_schedules_path, params: { break_minutes: brk, lunch_minutes: lunch }
      assert_match(/whole minutes/, flash[:alert], [ brk, lunch ].inspect)
    end
    assert_equal({ "break" => 15, "lunch" => 60 }, organizations(:summit).reload.block_lengths)
  end

  test "the agent page links admins to the schedule" do
    sign_in_as admin
    get agent_path(agent)
    assert_select "a[href=?]", schedules_path(team_id: agent.team_id), text: "Schedule"
    sign_out
    sign_in_as manager
    get agent_path(agent)
    assert_select "a", text: "Schedule", count: 0
  end

  # --- overnight shifts, and editing any shift ---

  test "an overnight shift is scheduled, shown on the day it starts, and flagged +1" do
    sign_in_as admin
    patch schedule_day_path, params: day_params(shift_start: "22:00", shift_end: "06:00",
                                                blocks: { "0" => { category: "break", start_time: "23:30", end_time: "23:45" }, "1" => { category: "lunch", start_time: "01:30", end_time: "02:30" } })
    assert_redirected_to schedules_path(week: MONDAY, team_id: agent.team_id)
    follow_redirect!
    assert_select "tr[data-user-id='#{agent.id}'] td[data-date='2026-11-02']", text: /10:00 PM–6:00 AM \+1/ do
      assert_select ".badge", text: /Break 11:30pm/
      assert_select ".badge", text: /Lunch 1:30am/
    end
    assert_select "tr[data-user-id='#{agent.id}'] td[data-date='2026-11-03']", text: /\+ add/
    log = AuditLog.where(action: "scheduled").last
    assert_equal "10:00 PM–6:00 AM +1", log.details["shift"]
    assert_equal [ "Break 11:30 PM–11:45 PM", "Lunch 1:30 AM–2:30 AM" ], log.details["blocks"]
  end

  test "every shift can be edited: day, overnight, bulk-made, and ones in the past" do
    sign_in_as admin
    past = Date.new(2026, 1, 5)
    post bulk_schedules_path, params: bulk_params([ agent.id ], shift_start: "22:00", shift_end: "06:00",
                                                  blocks: { "0" => { category: "lunch", start_time: "01:30", end_time: "02:30" } })
    patch schedule_day_path, params: day_params(date: past.iso8601)

    [ MONDAY, MONDAY + 3, past ].each do |date|
      get schedule_day_path(user_id: agent.id, date: date)
      assert_response :success, date.to_s
      assert_select "#day-form input#shift_start"
      assert_select "button", text: "Clear this day"
      patch schedule_day_path, params: day_params(date: date.iso8601, shift_start: "07:00", shift_end: "15:30", blocks: {})
      assert_equal "7:00 AM–3:30 PM", agent.schedules.find_by!(date: date).shift_text, date.to_s
    end

    patch schedule_day_path, params: day_params(shift_start: "21:00", shift_end: "05:00", blocks: {})   # and back to overnight
    assert_equal "9:00 PM–5:00 AM +1", agent.schedules.find_by!(date: MONDAY).shift_text
    assert_equal 0, ScheduleBlock.where(schedule: agent.schedules.find_by!(date: MONDAY)).count
  end

  test "the day form for an overnight shift shows its saved times and break order" do
    Schedules::Apply.call(users: [ agent ], dates: [ MONDAY ], shift_start: "22:00", shift_end: "06:00",
                          blocks: [ { category: "lunch", start_time: "01:30", end_time: "02:30" }, { category: "break", start_time: "23:30", end_time: "23:45" } ])
    sign_in_as admin
    get schedule_day_path(user_id: agent.id, date: MONDAY)
    assert_select "input#shift_start[value='22:00']"
    assert_select "input#shift_end[value='06:00']"
    assert_select "#block-rows input[name='blocks[0][start_time]'][value='23:30']"   # in the order they happen
    assert_select "#block-rows input[name='blocks[1][start_time]'][value='01:30']"
    assert_select "#overnight-note"
  end

  test "an overnight shift that runs into the next day's shift is refused with a clear message" do
    sign_in_as admin
    patch schedule_day_path, params: day_params(date: (MONDAY + 1).iso8601, shift_start: "05:00", shift_end: "13:00", blocks: {})
    patch schedule_day_path, params: day_params(shift_start: "22:00", shift_end: "06:00", blocks: {})
    assert_response :unprocessable_entity
    assert_select "#schedule-errors li", text: /runs into the Tue Nov 3 shift, which starts at 5:00 AM/
    assert_nil agent.schedules.find_by(date: MONDAY)
  end
end
