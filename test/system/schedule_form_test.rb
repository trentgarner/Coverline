require "application_system_test_case"

# The browser side of the schedule forms: default break / lunch lengths, full-day PTO / VTO,
# copy to the rest of the week, and scheduling a whole team in one pass.
class ScheduleFormTest < ApplicationSystemTestCase
  MONDAY = "2026-11-02".freeze

  setup { sign_in_through_browser(admin) }

  # Time inputs are fiddly to type into, so set the value and fire the same event typing would.
  def set_time(element, value)
    page.execute_script("arguments[0].value = arguments[1]; arguments[0].dispatchEvent(new Event('input', { bubbles: true }))", element, value)
  end

  def add_row(category, from: nil, to: nil)
    click_button "add-block"
    row = all(".block-row").last
    row.find("select").select(category)
    set_time(row.find("[data-role=start]"), from) if from
    set_time(row.find("[data-role=end]"), to) if to
    row
  end

  test "adding a break or lunch fills in the end time from the default length" do
    organizations(:summit).update_block_lengths(break_minutes: 10, lunch_minutes: 45)
    visit schedule_day_path(user_id: agent.id, date: MONDAY)
    row = add_row("Break", from: "10:30")
    assert_equal "10:40", row.find("[data-role=end]").value

    row.find("select").select("Lunch")
    assert_equal "11:15", row.find("[data-role=end]").value

    set_time(row.find("[data-role=end]"), "11:30")   # an end time typed by hand is left alone
    set_time(row.find("[data-role=start]"), "12:00")
    assert_equal "11:30", row.find("[data-role=end]").value
  end

  test "a meeting has no default length" do
    visit schedule_day_path(user_id: agent.id, date: MONDAY)
    row = add_row("Meeting", from: "14:00")
    assert_equal "", row.find("[data-role=end]").value
  end

  test "full day PTO or VTO hides the times, and only PTO and VTO offer it" do
    visit schedule_day_path(user_id: agent.id, date: MONDAY)
    row = add_row("PTO", from: "13:00", to: "15:00")
    wrap = row.find("[data-role=full-day-wrap]")
    assert wrap.visible?
    wrap.find("input").check
    assert row.find("[data-role=start]").disabled?
    assert row.find("[data-role=end]").disabled?

    row.find("select").select("Break")
    assert_not row.has_css?("[data-role=full-day-wrap]", visible: :visible)
    assert_not row.find("[data-role=start]").disabled?
    assert_not row.find("[data-role=end]", visible: :all).disabled?
  end

  test "rows can be removed" do
    visit schedule_day_path(user_id: agent.id, date: MONDAY)
    add_row("Break", from: "10:30")
    add_row("Lunch", from: "12:00")
    assert_equal 2, all(".block-row").size
    all(".block-row").first.find(".btn-close").click
    assert_equal 1, all(".block-row").size
  end

  test "schedule a day, copy it to the rest of the week, and see it on the grid" do
    visit schedule_day_path(user_id: agent.id, date: MONDAY)
    set_time(find("#shift_start"), "09:00")
    set_time(find("#shift_end"), "17:30")
    add_row("Break", from: "10:30")
    add_row("Lunch", from: "12:00")

    click_button "copy-rest-of-week"
    %w[2026-11-03 2026-11-04 2026-11-05 2026-11-06].each { |d| assert find("#copy_#{d}").checked?, d }
    assert_not find("#copy_2026-11-07").checked?
    assert_not find("#copy_2026-11-08").checked?

    click_button "Save schedule"
    assert_text "schedule saved for 5 days"
    row = find("tr[data-user-id='#{agent.id}']")
    %w[2026-11-02 2026-11-03 2026-11-04 2026-11-05 2026-11-06].each do |d|
      cell = row.find("td[data-date='#{d}']")
      assert cell.text.include?("9:00 AM–5:30 PM"), d
      assert cell.text.include?("Break 10:30am"), d
      assert cell.text.include?("Lunch 12:00pm"), d
    end
    assert row.find("td[data-date='2026-11-07']").text.include?("+ add")
  end

  test "bulk apply: tick a team, pick the week, add the breaks, done" do
    visit bulk_schedules_path(week: MONDAY)
    assert_equal 0, all("#bulk-agents input[name='user_ids[]']:checked").size
    find("input[id^='team_all_sales-team-a']").check
    assert_equal 2, all("#bulk-agents input[name='user_ids[]']:checked").size   # the whole of Team A
    find("input[id^='team_all_sales-team-a']").uncheck
    assert_equal 0, all("#bulk-agents input[name='user_ids[]']:checked").size
    find("input[id^='team_all_sales-team-a']").check

    set_time(find("#shift_start"), "08:00")
    set_time(find("#shift_end"), "16:30")
    add_row("Break", from: "10:00")
    add_row("Lunch", from: "12:00")
    add_row("Break", from: "14:30")
    click_button "Apply schedule"

    assert_text "Scheduled 2 agents on 5 days."
    assert_equal 10, Schedule.count
    assert_equal 30, ScheduleBlock.count
    assert_equal [ "8:00 AM–4:30 PM" ], Schedule.all.map(&:shift_text).uniq
    assert_equal %w[break break lunch], Schedule.first.blocks.map(&:category).sort
  end

  test "the form says so when a shift runs overnight, and breaks wrap past midnight" do
    visit schedule_day_path(user_id: agent.id, date: MONDAY)
    assert_not find("#overnight-note", visible: :all).visible?
    set_time(find("#shift_start"), "22:00")
    set_time(find("#shift_end"), "06:00")
    assert find("#overnight-note").visible?
    row = add_row("Lunch", from: "23:30")
    assert_equal "00:30", row.find("[data-role=end]").value   # 60 minutes later, past midnight

    set_time(find("#shift_end"), "23:00")
    assert_not find("#overnight-note", visible: :all).visible?
  end

  test "schedule a night shift in the browser and edit it afterwards" do
    visit schedule_day_path(user_id: agent.id, date: MONDAY)
    set_time(find("#shift_start"), "22:00")
    set_time(find("#shift_end"), "06:00")
    add_row("Lunch", from: "01:30")
    click_button "Save schedule"
    assert_text "schedule saved"
    assert find("tr[data-user-id='#{agent.id}'] td[data-date='#{MONDAY}']").text.include?("10:00 PM–6:00 AM +1")

    find("tr[data-user-id='#{agent.id}'] td[data-date='#{MONDAY}'] a").click   # click the cell to edit
    assert_equal "22:00", find("#shift_start").value
    set_time(find("#shift_end"), "07:00")
    click_button "Save schedule"
    assert find("tr[data-user-id='#{agent.id}'] td[data-date='#{MONDAY}']").text.include?("10:00 PM–7:00 AM +1")
  end
end
