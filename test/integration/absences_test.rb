require "test_helper"
require "turbo/broadcastable/test_helper"

# Marking an agent absent (plan section 6): managers for their own teams, admins and Super Users for anyone.
class AbsencesTest < ActionDispatch::IntegrationTest
  include Turbo::Broadcastable::TestHelper
  include ActionCable::TestHelper
  include AdherenceHelper

  setup do
    travel_to at("11:00")
    @alex = users(:agent_a1) # Team A (Maya's)
    @casey = users(:agent_c1) # Team C (Marco's)
  end

  def mark(user, date: DATE.iso8601, reason: "Called out sick") = post(agent_absences_path(user), params: { date: date, reason: reason })

  test "a manager marks an agent on their own team absent, with a reason, and it's audited" do
    sign_in_as manager
    assert_difference "Absence.count", 1 do
      mark(@alex)
    end
    assert_redirected_to agent_path(@alex)
    absence = Absence.sole
    assert_equal [ @alex, DATE, "manual", "Called out sick", manager ], [ absence.user, absence.date, absence.source, absence.reason, absence.created_by ]
    log = AuditLog.where(action: "marked_absent").last
    assert_equal [ manager, @alex.full_name, { "day" => "2026-11-02", "reason" => "Called out sick" } ], [ log.user, log.target_label, log.changes_hash ]
  end

  test "the reason is optional" do
    sign_in_as admin
    mark(@alex, reason: "")
    assert_nil Absence.sole.reason
  end

  test "a manager can't mark an agent on a team they weren't granted; it's as if the agent doesn't exist" do
    sign_in_as manager
    mark(@casey)
    assert_response :not_found
    assert_equal 0, Absence.count
  end

  test "agents can't mark anyone absent, themselves or others" do
    sign_in_as agent
    mark(agent)
    assert_redirected_to root_path
    mark(users(:agent_a2))
    assert_response :not_found
    assert_equal 0, Absence.count
  end

  test "admins and Super Users can for anyone in the organization, not for another organization" do
    [ admin, super_user ].each do |user|
      sign_in_as user
      mark(@casey, date: (DATE + user.id % 3 + 1).iso8601)
      assert_response :redirect
      sign_out
    end
    assert_equal 2, Absence.count
    sign_in_as admin
    mark(users(:other_agent))
    assert_response :not_found
  end

  test "it works for a day coming up and for a day in the past" do
    sign_in_as manager
    mark(@alex, date: (DATE + 5).iso8601)
    mark(@alex, date: (DATE - 3).iso8601)
    assert_equal [ DATE - 3, DATE + 5 ], Absence.order(:date).pluck(:date)
  end

  test "bad dates are refused, not turned into today" do
    sign_in_as manager
    mark(@alex, date: "next tuesday")
    assert_redirected_to agent_path(@alex)
    assert_equal "That isn't a valid date.", flash[:alert]
    mark(@alex, date: (DATE + 400).iso8601)
    assert_equal "Pick a date within a year of today.", flash[:alert]
    assert_equal 0, Absence.count
  end

  test "marking the same day twice is refused" do
    sign_in_as manager
    mark(@alex)
    mark(@alex, reason: "again")
    assert_match(/already marked absent/, flash[:alert])
    assert_equal "Called out sick", Absence.sole.reason
  end

  test "an automatic absence becomes a manual one when a manager marks it, keeping one row" do
    Absence.create!(user: @alex, date: DATE, source: "auto")
    sign_in_as manager
    mark(@alex, reason: "Confirmed sick")
    absence = Absence.sole
    assert_equal [ "manual", "Confirmed sick", manager ], [ absence.source, absence.reason, absence.created_by ]
    assert_match(/it was automatic/, flash[:notice])
  end

  test "a manual absence can be removed, and that's audited" do
    sign_in_as manager
    mark(@alex)
    assert_difference "Absence.count", -1 do
      delete agent_absence_path(@alex, Absence.sole)
    end
    assert_equal "absence_removed", AuditLog.last.action
  end

  test "an automatic absence can't be removed by hand; it clears itself when the agent logs in" do
    auto = Absence.create!(user: @alex, date: DATE, source: "auto")
    sign_in_as manager
    delete agent_absence_path(@alex, auto)
    assert_equal "Automatic absences clear themselves when the agent logs in.", flash[:alert]
    assert Absence.exists?(auto.id)
  end

  test "someone who can't mark absences can't remove them either, and other agents' absences can't be reached through a different agent" do
    absence = Absence.create!(user: @alex, date: DATE, source: "manual")
    sign_in_as agent
    delete agent_absence_path(@alex, absence)
    assert_redirected_to root_path
    sign_out
    sign_in_as manager
    delete agent_absence_path(users(:agent_a2), absence)                    # wrong agent in the URL
    assert_response :not_found
    assert Absence.exists?(absence.id)
  end

  test "a deactivated agent can't be marked" do
    sign_in_as admin
    mark(users(:inactive_agent))
    assert_redirected_to root_path
    assert_equal 0, Absence.count
  end

  test "marking someone absent today shows on the board and on their page" do
    Schedules::Apply.call(users: [ @alex ], dates: [ DATE ], shift_start: "09:00", shift_end: "17:00", blocks: [])
    sign_in_as manager
    mark(@alex)
    get board_path
    assert_select "tr#board_row_user_#{@alex.id}[data-absent='1'] .board-adherence .badge", text: "Absent"
    assert_includes css_select("tr#board_row_user_#{@alex.id}").first["data-markers"], '"absent":true'
    get agent_path(@alex)
    assert_select "#absent-banner", text: /Absent today: Called out sick/
    assert_select "#absences #absence-list tr[data-absence]", 1
  end

  test "the absence card is for people who can mark absences" do
    sign_in_as manager
    get agent_path(@alex)
    assert_select "#absences form[action=?]", agent_absences_path(@alex)
    get agent_path(@casey)
    assert_response :not_found
    sign_out
    sign_in_as agent
    get agent_path(agent)
    assert_select "#absences", count: 0
    assert_select "#day-numbers"                                            # but they see their own numbers
  end

  test "marking someone absent today updates open boards at once" do
    sign_in_as manager
    assert_turbo_stream_broadcasts([ teams(:team_a), :board ], count: 1) { mark(@alex) }
  end

  test "marking a past or future day changes no open board" do
    sign_in_as manager
    assert_no_turbo_stream_broadcasts([ teams(:team_a), :board ]) do
      mark(@alex, date: (DATE - 3).iso8601)
      mark(@alex, date: (DATE + 3).iso8601)
    end
    assert_equal 2, Absence.count
  end

  test "removing today's absence updates open boards at once, and removing another day's doesn't" do
    sign_in_as manager
    mark(@alex)
    mark(@alex, date: (DATE - 3).iso8601)
    today, past = Absence.find_by!(date: DATE), Absence.find_by!(date: DATE - 3)
    heard = -> { capture_turbo_stream_broadcasts([ teams(:team_a), :board ]).size }
    before = heard.call
    delete agent_absence_path(@alex, past)
    assert_equal before, heard.call, "a past day changes nothing on the board"
    delete agent_absence_path(@alex, today)
    assert_equal before + 1, heard.call
  end

  test "an absence for a day is judged in the organization's time zone, not the server's" do
    organizations(:summit).update!(timezone: "Pacific/Auckland")                 # a day ahead of Chicago
    sign_in_as manager
    today_there = Time.current.in_time_zone("Pacific/Auckland").to_date
    assert_turbo_stream_broadcasts([ teams(:team_a), :board ], count: 1) { mark(@alex, date: today_there.iso8601) }
    assert_equal [ today_there ], Absence.pluck(:date)
    post agent_absences_path(users(:agent_a2)), params: { reason: "no date given" }   # the default day is the organization's today
    assert_equal today_there, users(:agent_a2).absences.sole.date
  end
end
