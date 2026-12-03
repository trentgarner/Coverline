require "test_helper"
require "turbo/broadcastable/test_helper"

# Every minute the clock moves the numbers (plan section 6): the job recalculates and refreshes open boards.
class Board::TickJobTest < ActiveSupport::TestCase
  include Turbo::Broadcastable::TestHelper
  include ActionCable::TestHelper
  include AdherenceHelper

  def schedule(user, date: DATE) = Schedules::Apply.call(users: [ user ], dates: [ date ], shift_start: "09:00", shift_end: "17:00", blocks: [])

  test "every active agent's row is recalculated and swapped on the organization and team boards" do
    travel_to at("10:00")
    assert_turbo_stream_broadcasts([ organizations(:summit), :board ], count: 4) do         # Alex, Avery, Blake, Casey (not the inactive agent)
      assert_turbo_stream_broadcasts([ teams(:team_a), :board ], count: 2) do
        Board::TickJob.perform_now
      end
    end
  end

  test "it makes an automatic absence once the threshold passes, and the swapped row says so" do
    schedule(agent)
    travel_to at("09:59")
    Board::TickJob.perform_now
    assert_equal 0, Absence.count
    travel_to at("10:00")
    Board::TickJob.perform_now
    absence = Absence.sole
    assert_equal [ agent, DATE, "auto" ], [ absence.user, absence.date, absence.source ]
    html = capture_turbo_stream_broadcasts([ teams(:team_a), :board ]).last(2).map(&:to_html).join
    assert_includes html, "Absent"
  end

  test "each organization is judged in its own time zone" do
    schedule(agent)                                                          # summit: America/Chicago, 9-5 on Nov 2
    organizations(:other).update!(timezone: "Pacific/Honolulu")
    Schedules::Apply.call(users: [ users(:other_agent) ], dates: [ DATE ], shift_start: "09:00", shift_end: "17:00", blocks: [])
    travel_to at("10:05")                                                    # 10:05 in Chicago is 6:05 in Honolulu: that shift hasn't started
    Board::TickJob.perform_now
    assert_equal [ agent ], Absence.all.map(&:user)
  end

  test "an organization with no agents is fine" do
    Organization.create!(name: "Empty", timezone: "Europe/London")
    assert_nothing_raised { Board::TickJob.perform_now }
  end

  test "the job is scheduled every minute in production and development" do
    config = YAML.load_file(Rails.root.join("config/recurring.yml"))
    %w[production development].each do |env|
      assert_equal({ "class" => "Board::TickJob", "schedule" => "every minute" }, config.dig(env, "board_tick"), env)
    end
  end
end
