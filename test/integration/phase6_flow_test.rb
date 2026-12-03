require "test_helper"

# A whole morning through the real doors: the phone webhook and the minute tick.
class Phase6FlowTest < ActionDispatch::IntegrationTest
  include AdherenceHelper

  setup do
    @key = organizations(:summit).generate_api_key!
    @alex = users(:agent_a1)
    Schedules::Apply.call(users: [ @alex ], dates: [ DATE ], shift_start: "09:00", shift_end: "17:00", blocks: [])
  end

  def phone(code, clock, id)
    post api_v1_status_events_path, params: { agent_id: "A1001", status_code: code, occurred_at: at(clock).utc.iso8601, event_id: id }.to_json,
         headers: { "Authorization" => "Bearer #{@key}", "Content-Type" => "application/json" }
    assert_response :success
  end

  test "a no-show becomes an automatic absence, then a late login when they finally log in" do
    travel_to at("09:30")
    Board::TickJob.perform_now
    assert_equal 0, Absence.count, "only 30 minutes: not absent yet"
    travel_to at("10:00")
    Board::TickJob.perform_now
    assert_equal "auto", Absence.sole.source

    travel_to at("10:25")
    phone("Ready", "10:25", "e1")                                                              # the agent logs in
    assert_equal 0, Absence.count, "the login removed the automatic absence at once"
    flags = @alex.flags.order(:kind).map { |f| [ f.kind, f.occurred_at, f.minutes ] }
    assert_equal [ [ "late_login", at("09:00"), 85 ], [ "out_of_adherence", at("09:00"), 85 ] ], flags
    sign_in_as admin
    get board_path
    assert_select "tr#board_row_user_#{@alex.id}[data-late='1'][data-absent='0']"
  end

  test "a long break is flagged live while it is still going, and keeps growing until they come back" do
    travel_to at("10:50")
    phone("Ready", "09:00", "a")
    phone("Break", "10:30", "b")
    flag = @alex.flags.find_by!(kind: "long_break")
    assert_equal [ at("10:45"), 20 ], [ flag.occurred_at, flag.minutes ]
    travel_to at("11:00")
    Board::TickJob.perform_now
    assert_equal 30, flag.reload.minutes
    phone("Ready", "11:00", "c")
    Board::TickJob.perform_now
    assert_equal 30, flag.reload.minutes, "the break ended at 30 minutes, so that is its length"
    assert_equal 1, @alex.flags.where(kind: "long_break").count
  end

  test "an agent who ends the day short appears on the end-of-day list data" do
    travel_to at("17:30")
    phone("Ready", "09:00", "a")
    phone("LOGGEDOUT", "16:00", "b")                                                           # 7 hours
    sign_in_as admin
    get board_path
    row = css_select("tr#board_row_user_#{@alex.id}").first
    assert_equal [ "short", "1", "1" ], [ row["data-tst-state"], row["data-finished"], row["data-end-of-day"] ]
    assert_select "tr#board_row_user_#{@alex.id} .board-tag", text: "TST"
  end

  test "times with no offset are refused by the webhook" do
    travel_to at("10:00")
    post api_v1_status_events_path, params: { agent_id: "A1001", status_code: "Ready", occurred_at: "2026-11-02T09:00:00", event_id: "naive" }.to_json,
         headers: { "Authorization" => "Bearer #{@key}", "Content-Type" => "application/json" }
    result = JSON.parse(response.body)
    result = result["results"]&.first || result
    assert_equal "invalid", result["outcome"]
    assert_match(/time zone or offset/, result["detail"])
    assert_equal 0, @alex.status_events.count
  end
end
