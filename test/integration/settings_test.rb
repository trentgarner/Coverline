require "test_helper"

# Settings -> Targets (plan sections 6 and 7): Admin and Super User only.
class SettingsTest < ActionDispatch::IntegrationTest
  include AdherenceHelper

  GOOD = { tst_hours: "7.5", cft_percent: "75", late_grace_minutes: "2", early_leave_grace_minutes: "4",
           absence_after_minutes: "45", out_of_adherence_grace_minutes: "6" }.freeze

  test "agents and managers can't open or change settings, and don't see the link" do
    [ agent, manager ].each do |user|
      sign_in_as user
      get settings_path
      assert_redirected_to root_path
      patch settings_path, params: GOOD
      assert_redirected_to root_path
      get root_path
      assert_select "nav a", text: "Settings", count: 0
    end
    assert_equal 480, organizations(:summit).reload.targets.tst_minutes
  end

  test "an admin and a Super User see the form with the current values" do
    [ admin, super_user ].each do |user|
      sign_in_as user
      get settings_path
      assert_response :success
      assert_select "nav a", text: "Settings"
      assert_select "input#tst_hours[value='8']"
      assert_select "input#cft_percent[value='80']"
      assert_select "input#late_grace_minutes[value='3']"
      assert_select "input#early_leave_grace_minutes[value='3']"
      assert_select "input#absence_after_minutes[value='60']"
      assert_select "input#out_of_adherence_grace_minutes[value='5']"
      sign_out
    end
  end

  test "saving changes the targets (hours can be a decimal) and writes to the audit log" do
    sign_in_as admin
    patch settings_path, params: GOOD
    assert_redirected_to settings_path
    follow_redirect!
    assert_select "input#tst_hours[value='7.5']"
    t = organizations(:summit).reload.targets
    assert_equal [ 450, 75, 2, 4, 45, 6 ], [ t.tst_minutes, t.cft_percent, t.late_grace_minutes, t.early_leave_grace_minutes, t.absence_after_minutes, t.out_of_adherence_grace_minutes ]
    log = AuditLog.where(action: "updated", target_type: "Organization").last
    assert_equal admin, log.user
    assert_equal({ "tst_minutes" => [ 480, 450 ], "cft_percent" => [ 80, 75 ], "late_grace_minutes" => [ 3, 2 ], "early_leave_grace_minutes" => [ 3, 4 ],
                   "absence_after_minutes" => [ 60, 45 ], "out_of_adherence_grace_minutes" => [ 5, 6 ] }, log.changes_hash)
  end

  test "saving without changing anything writes nothing to the audit log" do
    sign_in_as admin
    patch settings_path, params: GOOD.merge(tst_hours: "8", cft_percent: "80", late_grace_minutes: "3", early_leave_grace_minutes: "3", absence_after_minutes: "60", out_of_adherence_grace_minutes: "5")
    assert_no_difference "AuditLog.count" do
      patch settings_path, params: GOOD.merge(tst_hours: "8", cft_percent: "80", late_grace_minutes: "3", early_leave_grace_minutes: "3", absence_after_minutes: "60", out_of_adherence_grace_minutes: "5")
    end
  end

  test "bad values are explained, nothing is saved, and what was typed stays in the form" do
    sign_in_as admin
    patch settings_path, params: GOOD.merge(cft_percent: "150", absence_after_minutes: "abc")
    assert_response :unprocessable_entity
    assert_select "#settings-errors li", text: "CFT target must be a whole percent from 1 to 100."
    assert_select "#settings-errors li", text: "Absent after must be whole minutes from 1 to 720."
    assert_select "input#cft_percent[value='150']"
    assert_select "input#tst_hours[value='7.5']"
    assert_equal 80, organizations(:summit).reload.targets.cft_percent
  end

  test "one organization's settings don't touch another's" do
    sign_in_as users(:other_admin)
    patch settings_path, params: GOOD
    assert_equal 450, organizations(:other).reload.targets.tst_minutes
    assert_equal 480, organizations(:summit).reload.targets.tst_minutes
  end

  # --- plan: "changing a target in Settings updates the flags" ---

  test "changing the CFT target changes who the board flags, straight away" do
    travel_to at("11:00")
    put_event(agent, :available, "09:00")
    put_event(agent, :break, "10:00")                                      # 60 of 120 logged minutes = 50% CFT
    sign_in_as admin
    get board_path
    assert_select "tr#board_row_user_#{agent.id}[data-cft-below='1']"
    assert_select "tr#board_row_user_#{agent.id} .board-tag", text: "CFT"
    patch settings_path, params: GOOD.merge(cft_percent: "40")
    get board_path
    assert_select "tr#board_row_user_#{agent.id}[data-cft-below='0']"
    assert_select "tr#board_row_user_#{agent.id} .board-tag", text: "CFT", count: 0
    patch settings_path, params: GOOD.merge(cft_percent: "60")
    get board_path
    assert_select "tr#board_row_user_#{agent.id}[data-cft-below='1']"
  end

  test "changing the TST target changes who is short" do
    travel_to at("17:30")
    schedule_day(agent)
    put_event(agent, :available, "09:00")
    put_event(agent, :offline, "16:00")                                    # 7 hours logged
    sign_in_as admin
    patch settings_path, params: GOOD.merge(tst_hours: "8")
    get board_path
    assert_select "tr#board_row_user_#{agent.id}[data-tst-state='short']"
    patch settings_path, params: GOOD.merge(tst_hours: "7")
    get board_path
    assert_select "tr#board_row_user_#{agent.id}[data-tst-state='met']"
  end

  test "changing a grace period adds and removes the saved flags" do
    travel_to at("11:00")
    schedule_day(agent)
    put_event(agent, :available, "09:08")                                  # 8 minutes late
    sign_in_as admin
    patch settings_path, params: GOOD.merge(late_grace_minutes: "10")
    assert_empty agent.flags.where(kind: "late_login")
    patch settings_path, params: GOOD.merge(late_grace_minutes: "3")
    flag = agent.flags.find_by!(kind: "late_login")
    assert_equal [ at("09:00"), 8 ], [ flag.occurred_at, flag.minutes ]
    patch settings_path, params: GOOD.merge(late_grace_minutes: "10")
    assert_empty agent.flags.reload.where(kind: "late_login")
  end

  test "changing how long until an absence changes who is marked absent" do
    travel_to at("09:40")
    schedule_day(agent)
    sign_in_as admin
    patch settings_path, params: GOOD.merge(absence_after_minutes: "60")
    assert_equal 0, Absence.count
    patch settings_path, params: GOOD.merge(absence_after_minutes: "30")
    assert_equal [ agent ], Absence.all.map(&:user)
    patch settings_path, params: GOOD.merge(absence_after_minutes: "60")
    assert_equal 0, Absence.count, "an automatic absence goes away when it is no longer due"
  end

  private

  def put_event(user, status, clock)
    time = at(clock)
    user.status_events.where(ended_at: nil).update_all(ended_at: time)
    user.status_events.create!(status: statuses(status), started_at: time, source: "phone")
  end

  def schedule_day(user) = Schedules::Apply.call(users: [ user ], dates: [ DATE ], shift_start: "09:00", shift_end: "17:00", blocks: [])
end
