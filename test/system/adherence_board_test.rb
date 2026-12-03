require "application_system_test_case"
require "net/http"

# Phase 6 "done when", in a real browser:
#  - agents below the CFT target appear in the spotlight live
#  - agents under the TST target are flagged at the end of the day
#  - changing a target in Settings updates the flags
#  - a late login, a left-early and an absence all render correctly on the tracker
# Time is held still (travel_to); the browser uses the server's clock for its "now".
class AdherenceBoardSystemTest < ApplicationSystemTestCase
  include AdherenceHelper

  setup do
    @key = organizations(:summit).generate_api_key!
    @alex, @avery, @blake, @casey = users(:agent_a1), users(:agent_a2), users(:agent_b1), users(:agent_c1)
    Schedules::Apply.call(users: [ @alex, @avery, @blake, @casey ], dates: [ DATE ], shift_start: "09:00", shift_end: "17:00", blocks: [])
  end

  def put(user, status, clock)
    time = at(clock)
    user.status_events.where(ended_at: nil).update_all(ended_at: time)
    user.status_events.create!(status: statuses(status), started_at: time, source: "phone")
  end

  # Like the phone system: an event over HTTP, stamped with the (held) current time.
  def phone_event(agent_id, code)
    uri = URI.join(Capybara.current_session.server.base_url, "/api/v1/status_events")
    req = Net::HTTP::Post.new(uri, "Content-Type" => "application/json", "Authorization" => "Bearer #{@key}")
    req.body = { agent_id: agent_id, status_code: code, occurred_at: Time.current.utc.iso8601, event_id: SecureRandom.uuid }.to_json
    assert_equal "200", Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }.code
  end

  def tick = Board::TickJob.perform_now
  def row(user) = "tr#board_row_user_#{user.id}"

  def open_board_as(user)
    sign_in_through_browser(user)
    visit board_path
    assert_selector "#live-badge", text: "Live", wait: 5
  end

  def style_of(selector) = find(selector, match: :first)[:style]
  def left_and_width(selector) = style_of(selector).then { |s| [ s[/left:\s*([\d.]+)%/, 1].to_f, s[/width:\s*([\d.]+)%/, 1].to_f ] }

  # --- CFT: live, and they drop off when they recover ---

  test "an agent whose CFT drops below the target appears in the spotlight live, and drops off when they recover" do
    travel_to at("10:00")
    put(@alex, :available, "09:00")
    open_board_as(admin)
    assert_selector "#spotlight-cft", text: "Nobody right now"

    phone_event("A1001", "Break")                                           # Alex goes on Break at 10:00
    travel_to at("11:00")                                                   # an hour later: 60 of 120 logged minutes are Available
    tick
    assert_selector "#spotlight-cft li", text: "Alex Agent", wait: 3
    assert_selector "#spotlight-cft li", text: "50%"
    assert_selector "#spotlight-cft li", text: "Break 60m"                  # where the time went
    assert_selector "#{row(@alex)} .board-tag", text: "CFT"
    assert_selector "#{row(@alex)}.board-row-below"
    assert_selector "#spotlight-cft .badge", text: "1"

    phone_event("A1001", "Ready")                                           # back on the phones
    travel_to at("15:00")                                                   # 5 more hours Available: (60 + 240) of 360 minutes = 83.3%
    tick
    assert_no_selector "#spotlight-cft li", text: "Alex Agent", wait: 3
    assert_no_selector "#{row(@alex)} .board-tag", text: "CFT"
    assert_selector "#{row(@alex)} .board-cft", text: "83.3%"
  end

  # --- TST: flagged at the end of the day ---

  test "an agent who finishes under the TST target is flagged at the end of the day, with the breakdown" do
    travel_to at("17:30")
    put(@alex, :available, "09:00")
    put(@alex, :break, "12:00")
    put(@alex, :available, "12:30")
    put(@alex, :offline, "16:00")                                           # 7 hours logged against 8
    put(@avery, :available, "09:00")
    put(@avery, :offline, "17:00")                                          # a full 8
    open_board_as(admin)
    assert_selector "#spotlight-tst li", text: "Alex Agent"
    assert_selector "#spotlight-tst li", text: "7h 00m"
    assert_selector "#spotlight-tst li", text: "finished short"
    assert_no_selector "#spotlight-tst li", text: "Avery Agent"
    assert_selector "#spotlight-eod li", text: "Alex Agent"
    assert_selector "#spotlight-eod li", text: "Break 30m"
    assert_selector "#{row(@alex)}.board-row-below"
    assert_selector "#{row(@alex)} .board-tag", text: "TST"
    assert_no_selector "#{row(@avery)}.board-row-below"
  end

  test "during the day TST shows whether the target can still be reached" do
    travel_to at("12:00")
    put(@alex, :available, "09:00")                                          # 3h logged + 5h left = 8h: still possible
    put(@avery, :available, "09:30")                                         # 2.5h + 5h = 7.5h: not possible
    open_board_as(admin)
    assert_selector "#{row(@alex)} .board-tst", text: "can reach"
    assert_selector "#{row(@avery)} .board-tst", text: "can't reach"
    assert_selector "#spotlight-tst li", text: "Avery Agent"
    assert_no_selector "#spotlight-tst li", text: "Alex Agent"
  end

  # --- Settings: changing a target updates the flags, on a board that is already open ---

  test "changing the CFT target in Settings updates an open board without a reload" do
    travel_to at("11:00")
    put(@alex, :available, "09:00")
    put(@alex, :break, "10:00")                                              # 50% CFT
    using_session(:board) { open_board_as(admin); assert_selector "#spotlight-cft li", text: "Alex Agent" }

    using_session(:settings) do
      sign_in_through_browser(admin)
      visit settings_path
      fill_in "cft_percent", with: "40"
      click_button "Save targets"
      assert_text "Targets saved"
    end
    using_session(:board) do
      assert_no_selector "#spotlight-cft li", text: "Alex Agent", wait: 3
      assert_selector "#spotlight-cft", text: "Below CFT target (40%)"
      assert_no_selector "#{row(@alex)} .board-tag", text: "CFT"
    end

    using_session(:settings) do
      fill_in "cft_percent", with: "60"
      click_button "Save targets"
      assert_text "Targets saved"
    end
    using_session(:board) do
      assert_selector "#spotlight-cft li", text: "Alex Agent", wait: 3
      assert_selector "#{row(@alex)} .board-tag", text: "CFT"
    end
  end

  # --- the tracker ---

  test "a late login, a left-early and an absence are drawn in the right places on the tracker" do
    travel_to at("15:30")
    put(@alex, :available, "09:10")                                          # late by 10 minutes
    put(@avery, :available, "09:00")
    put(@avery, :offline, "13:30")                                           # left early, 3.5 hours before the end
    Absence.create!(user: @blake, date: DATE, source: "manual", reason: "Called out")
    put(@casey, :available, "09:00")                                         # on time, still there
    open_board_as(admin)
    # The axis runs 9 AM to 5 PM here (480 minutes), so a minute is 1/4.8 of a percent.
    assert_selector "#{row(@alex)} .board-bar .board-gap", count: 1
    left, width = left_and_width("#{row(@alex)} .board-bar .board-gap")
    assert_in_delta 0.0, left, 0.2                                           # starts at the shift start, 9:00
    assert_in_delta 10 / 4.8, width, 0.2                                     # 9:00 to 9:10
    assert_selector "#{row(@alex)} .board-bar .board-line", count: 1

    left, width = left_and_width("#{row(@avery)} .board-bar .board-gap")
    assert_in_delta 270 / 4.8, left, 0.2                                     # starts at the logout, 1:30 PM
    assert_in_delta 210 / 4.8, width, 0.2                                    # runs to the shift end, 5:00 PM
    assert_selector "#{row(@avery)} .board-bar .board-line", count: 1

    assert_selector "#{row(@blake)} .board-bar .board-absent", text: "Absent"
    left, width = left_and_width("#{row(@blake)} .board-bar .board-absent")
    assert_in_delta 0.0, left, 0.2
    assert_in_delta 100.0, width, 0.2                                        # the whole shift
    assert_no_selector "#{row(@blake)} .board-bar .board-gap"

    assert_no_selector "#{row(@casey)} .board-bar .board-gap"
    assert_no_selector "#{row(@casey)} .board-bar .board-absent"
    assert_selector "#{row(@casey)} .board-bar .board-sched-working"          # the schedule is drawn as the background
    assert_selector "#{row(@casey)} .board-bar .board-seg"                    # with the statuses over it
    assert_selector ".board-axis .board-tick", minimum: 8
  end

  test "the markers appear as it happens: a no-show becomes a red Absent bar, then a late marker when they log in" do
    travel_to at("09:20")
    put(@casey, :available, "09:00")
    open_board_as(admin)
    assert_selector "#{row(@blake)} .board-bar .board-gap", count: 1          # 20 minutes past the 3 minute grace and still not here
    assert_no_selector "#{row(@blake)} .board-bar .board-absent"

    travel_to at("10:00")
    tick                                                                     # the threshold passes: an automatic absence
    assert_selector "#{row(@blake)} .board-bar .board-absent", text: "Absent", wait: 3
    assert_selector "#{row(@blake)} .board-adherence .badge", text: "Absent"

    travel_to at("10:25")
    phone_event("B1001", "Ready")                                            # Blake finally logs in
    assert_no_selector "#{row(@blake)} .board-bar .board-absent", wait: 3
    assert_selector "#{row(@blake)} .board-bar .board-gap", count: 1          # it is a late login now
  end

  # --- filters, sorting, footer ---

  test "filters for below target and out of adherence, sorting by adherence, and the footer totals" do
    travel_to at("15:30")
    put(@alex, :available, "09:10")                                          # late; 6h20m + 1.5h left < 8h
    put(@avery, :available, "09:00")
    put(@avery, :offline, "13:30")                                           # left early, offline and out of adherence
    Absence.create!(user: @blake, date: DATE, source: "manual")
    put(@casey, :available, "09:00")
    open_board_as(admin)

    within("#board-summary") do
      assert_text "Late logins 1"
      assert_text "Left early 1"
      assert_text "Absent 1"
      assert_text "Out of adherence now 1"
      assert_text "Short on TST 2"                                            # Alex and Avery can't reach 8h; Blake is excluded; Casey can
    end

    check "below-only"
    assert_selector "#board tr.board-row:not([hidden])", count: 2
    assert_selector "#{row(@alex)}:not([hidden])"
    assert_selector "#{row(@avery)}:not([hidden])"
    assert_includes page.current_url, "below=1"
    uncheck "below-only"

    check "ooa-only"
    assert_selector "#board tr.board-row:not([hidden])", count: 1
    assert_selector "#{row(@avery)}:not([hidden])"
    visit current_url                                                        # a reload keeps the filter
    assert_selector "#board tr.board-row:not([hidden])", count: 1, wait: 5
    uncheck "ooa-only"

    find("select[aria-label='Sort by']").select("Sort: adherence (lowest first)")
    names = all("#board tbody[data-team-body]:first-of-type tr.board-row .board-agent a").map(&:text)
    assert_equal [ "Avery Agent", "Alex Agent" ], names                       # Team A: Avery (offline since 1:30) is lower than Alex
  end

  test "the agent page shows the tracker with the schedule on top and what happened underneath" do
    travel_to at("15:30")
    put(@alex, :available, "09:10")
    sign_in_through_browser(admin)
    visit agent_path(@alex)
    assert_selector "#day-bar-card .board-bar-stacked .board-lane-sched .board-sched-working"
    assert_selector "#day-bar-card .board-lane-actual .board-seg"
    assert_selector "#day-bar-card .board-gap"
    assert_selector "#day-numbers #stat-tst", text: "6h 20m"
  end

  # --- regressions: a page refresh must not blank the JavaScript-drawn parts ---

  def on_next_morph = page.execute_script("window.morphed = false; document.addEventListener('turbo:morph', () => { window.morphed = true })")
  # The refresh is debounced by Turbo, so it lands a moment after the broadcast.
  def wait_for_morph = Timeout.timeout(5) { sleep 0.1 until page.evaluate_script("window.morphed") }

  test "the spotlight and footer are still there after the board refreshes itself" do
    travel_to at("11:00")
    put(@alex, :available, "09:00")
    put(@alex, :break, "10:00")                                                # 50% CFT
    open_board_as(admin)
    assert_selector "#spotlight-cft li", text: "Alex Agent"
    assert_selector "#board-summary", text: "Team CFT"
    on_next_morph
    Board::Broadcaster.roster_changed(organizations(:summit), organizations(:summit).teams.to_a)   # tells open boards to reload
    wait_for_morph
    assert_selector "#spotlight-cft li", text: "Alex Agent"
    assert_selector "#board-summary", text: "Team CFT"
    assert_selector "#{row(@alex)} .board-bar .board-sched-working"            # and the trackers
  end

  test "the agent page tracker is still drawn after the page refreshes" do
    travel_to at("15:30")
    put(@alex, :available, "09:10")
    sign_in_through_browser(admin)
    visit agent_path(@alex)
    assert_selector "#day-bar-card .board-gap"
    on_next_morph
    Board::Broadcaster.status_changed(@alex)                                   # refreshes that agent's own page
    wait_for_morph
    assert_selector "#day-bar-card .board-bar-stacked .board-sched-working"
    assert_selector "#day-bar-card .board-gap"
  end

  test "left early and absent are drawn on the agent page too, in the same places" do
    travel_to at("15:30")
    put(@avery, :available, "09:00")
    put(@avery, :offline, "13:30")
    Absence.create!(user: @blake, date: DATE, source: "manual")
    sign_in_through_browser(admin)
    visit agent_path(@avery)
    left, width = left_and_width("#day-bar-card .board-gap")
    assert_in_delta 270 / 4.8, left, 0.2
    assert_in_delta 210 / 4.8, width, 0.2
    assert_selector "#day-bar-card .board-line"
    visit agent_path(@blake)
    assert_selector "#day-bar-card .board-absent", text: "Absent"
    left, width = left_and_width("#day-bar-card .board-absent")
    assert_in_delta 0.0, left, 0.2
    assert_in_delta 100.0, width, 0.2
  end
end
