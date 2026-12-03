require "test_helper"

# What the board and the agent's page show once there are schedules: scheduled now, adherence, TST, CFT, the markers
# and the tags (plan section 4). The arithmetic itself is covered by the calculator and evaluator tests.
class AdherenceBoardTest < ActionDispatch::IntegrationTest
  include AdherenceHelper

  BLOCKS = [ { "category" => "lunch", "start_time" => "12:00", "end_time" => "13:00" } ].freeze

  setup do
    travel_to at("14:00")
    @alex, @avery, @blake, @casey = users(:agent_a1), users(:agent_a2), users(:agent_b1), users(:agent_c1)
    Schedules::Apply.call(users: [ @alex, @avery, @blake, @casey ], dates: [ DATE ], shift_start: "09:00", shift_end: "17:00", blocks: BLOCKS)
  end

  def put(user, status, clock)
    time = at(clock)
    user.status_events.where(ended_at: nil).update_all(ended_at: time)
    user.status_events.create!(status: statuses(status), started_at: time, source: "phone")
  end

  def data(user) = css_select("tr#board_row_user_#{user.id}").first
  def row(user) = "tr#board_row_user_#{user.id}"

  test "a row shows what's scheduled now, adherence, TST, CFT and the day's adherence" do
    put(@alex, :available, "09:00")
    put(@alex, :break, "10:00")
    put(@alex, :available, "10:15")
    sign_in_as admin
    get board_path
    assert_response :success
    assert_select "#{row(@alex)} .board-scheduled", text: "Working"
    assert_select "#{row(@alex)} .board-adherence span[title='In adherence']"
    assert_select "#{row(@alex)} .board-tst", text: /5h 00m/                                   # 9:00 to 14:00
    assert_select "#{row(@alex)} .board-cft", text: /95%/                                      # 285 of 300 minutes available
    assert_select "#{row(@alex)} .board-today"
    d = data(@alex)
    assert_equal 5 * 3600, d["data-logged-s"].to_i
    assert_equal (5 * 60 - 15) * 60, d["data-cft-s"].to_i
    assert_equal "on_track", d["data-tst-state"]
    assert_equal "0", d["data-cft-below"]
  end

  test "the schedule is sent to the tracker as real times, with blocks" do
    sign_in_as admin
    get board_path
    schedule = JSON.parse(data(@alex)["data-schedule"])
    assert_equal [ at("09:00").to_i * 1000, at("17:00").to_i * 1000 ], [ schedule["start"], schedule["end"] ]
    assert_equal [ [ at("12:00").to_i * 1000, at("13:00").to_i * 1000, "lunch" ] ], schedule["blocks"]
  end

  test "an agent with no schedule today has no schedule data, and no adherence figures" do
    @blake.schedules.destroy_all
    put(@blake, :available, "09:00")
    sign_in_as admin
    get board_path
    assert_equal "null", data(@blake)["data-schedule"]
    assert_select "#{row(@blake)} .board-scheduled", text: "—"
    assert_select "#{row(@blake)} .board-today", text: "—"
    assert_select "#{row(@blake)} .board-tst", text: /5h 00m/                                  # TST is still counted
  end

  test "late, left early and absent each get their marker data" do
    put(@alex, :available, "09:10")                                                           # late
    put(@avery, :available, "09:00")
    put(@avery, :offline, "13:30")                                                            # left early
    Absence.create!(user: @blake, date: DATE, source: "manual")                               # absent
    sign_in_as admin
    get board_path
    late = JSON.parse(data(@alex)["data-markers"])
    assert_equal [ at("09:00").to_i * 1000, at("09:10").to_i * 1000 ], late["late"]
    assert_equal [ "1", "0", "0" ], [ data(@alex)["data-late"], data(@alex)["data-early"], data(@alex)["data-absent"] ]
    early = JSON.parse(data(@avery)["data-markers"])
    assert_equal [ at("13:30").to_i * 1000, at("17:00").to_i * 1000 ], early["early"]
    assert_equal "1", data(@avery)["data-early"]
    assert_equal true, JSON.parse(data(@blake)["data-markers"])["absent"]
    assert_select "#{row(@blake)} .board-adherence .badge", text: "Absent"
    assert_select "#{row(@blake)} .board-tst", text: "—"                                      # excluded from TST and CFT
    assert_select "#{row(@blake)} .board-cft", text: "—"
  end

  test "an agent below the CFT target gets the red tag; so does one who can't reach TST" do
    put(@alex, :available, "09:00")
    put(@alex, :break, "09:30")                                                               # 30 of 300 minutes available: CFT 10%
    put(@avery, :available, "11:00")                                                          # 3 hours logged, 3 left: 6 < 8
    put(@blake, :available, "09:00")                                                          # a full day so far: nothing to flag
    sign_in_as admin
    get board_path
    assert_select "#{row(@alex)}.board-row-below"
    assert_select "#{row(@alex)} .board-tag", text: "CFT"
    assert_select "#{row(@avery)}.board-row-below"
    assert_select "#{row(@avery)} .board-tag", text: "TST"
    assert_select "#{row(@avery)} .board-tag", text: "CFT", count: 0
    assert_select "#{row(@blake)}.board-row-below", count: 0
  end

  test "out of adherence is shown with how long" do
    put(@alex, :available, "09:00")                                                           # stayed Available through lunch, but it's over by 2:00
    put(@blake, :available, "09:00")
    put(@blake, :break, "13:30")                                                              # scheduled to work, on Break since 1:30
    sign_in_as admin
    get board_path
    assert_equal "0", data(@alex)["data-out-now"], "back in line after lunch ended at 1:00"
    assert_equal "1", data(@blake)["data-out-now"]
    assert_select "#{row(@blake)} .board-adherence .text-danger", text: /30m/
    assert_select "#{row(@alex)} .board-adherence span[title='In adherence']"
  end

  test "the spotlight, filters and footer are on the page for the browser to fill" do
    sign_in_as admin
    get board_path
    assert_select "#spotlight[data-board-target='spotlight']"
    assert_select "input#below-only"
    assert_select "input#ooa-only"
    assert_select "select option[value='adherence']"
    assert_select "#board-summary"
    assert_select "[data-board-cft-target-value='80'][data-board-tst-target-value='28800']"
    assert_select "th", text: /Schedule tracker/
    %w[Scheduled Adherence TST CFT Today].each { |heading| assert_select "#board thead th", text: /#{heading}/ }
  end

  test "managers see the same figures, for their own teams only" do
    put(@alex, :available, "09:00")
    put(@casey, :available, "09:00")
    sign_in_as manager
    get board_path
    assert_select row(@alex)
    assert_select row(@casey), count: 0
    assert_select "#{row(@alex)} .board-tst", text: /5h 00m/
  end

  test "the Settings link on the board is for admins only" do
    sign_in_as admin
    get board_path
    assert_select "a[href=?]", settings_path, text: "change"
    sign_out
    sign_in_as manager
    get board_path
    assert_select "a[href=?]", settings_path, count: 0
  end

  # --- the agent's own page and home ---

  test "an agent's page shows their numbers, flags, and a tracker with the schedule" do
    put(@alex, :available, "09:10")
    put(@alex, :break, "10:00")
    put(@alex, :available, "10:30")
    sign_in_as admin
    get agent_path(@alex)
    assert_select "#day-numbers #stat-adherence"
    assert_select "#stat-tst", text: /4h 50m of 7h 52m/                                      # 8h less the 3:59 + 3:59 allowances on a 9-5 shift
    assert_select "#stat-tst", text: /up to 3:59 late and\s+leaving up to 3:59 early are allowed, so 7h 52m counts as met/
    assert_select "#stat-tst", text: /can still reach|can't reach/
    assert_select "#stat-cft", text: /target 80%/
    assert_select "#stat-cft", text: /Break 30m/
    assert_select "#todays-flags li[data-kind='late_login']", text: /Late login: 10 min/
    assert_select "#todays-flags li[data-kind='long_break']", text: /Long break from 10:15 AM: 30 min/
    tracker = css_select("#day-bar-card [data-controller='day-bar']").first
    assert_equal at("09:00").to_i * 1000, JSON.parse(tracker["data-day-bar-schedule-value"])["start"]
    assert_equal [ at("09:00").to_i * 1000, at("09:10").to_i * 1000 ], JSON.parse(tracker["data-day-bar-markers-value"])["late"]
    assert_select ".board-bar-stacked"
  end

  test "an agent with no schedule gets an empty schedule for the tracker, not an error" do
    @alex.schedules.destroy_all
    sign_in_as admin
    get agent_path(@alex)
    assert_response :success
    assert_equal "{}", css_select("[data-day-bar-schedule-value]").first["data-day-bar-schedule-value"]
    assert_select "#stat-tst", text: /no schedule today/
  end

  test "an agent sees their own numbers on their home page" do
    put(@alex, :available, "09:00")
    sign_in_as @alex
    get root_path
    assert_select "#my-numbers", text: /Adherence today 80%.*TST 5h 00m.*CFT 100%/m   # Available through the scheduled lunch hour: 4 of 5 hours matched
  end

  test "managers and others looking at a non-agent page get no agent numbers" do
    sign_in_as admin
    get agent_path(manager)
    assert_response :success
    assert_select "#day-numbers", count: 0
    assert_select "#absences", count: 0
  end
end
