require "test_helper"

# The seed file is fake development data with a known password. It must never reach production.
class SeedsTest < ActiveSupport::TestCase
  SEEDS = Rails.root.join("db/seeds.rb").to_s

  # Loads the seed file as if Rails were running in the given environment, then puts the real one back.
  def run_seeds(env)
    real = Rails.env.to_s
    Rails.env = env
    capture_io { load SEEDS }
  ensure
    Rails.env = real
  end

  test "outside production, seeding an empty database creates the fake org, people and schedules" do
    Organization.destroy_all   # start from nothing, like a new database (rolled back after the test)
    run_seeds("development")
    assert_equal "Summit Sales Co (fake)", Organization.sole.name
    assert User.exists?(email_address: "super@example.com")
    assert Schedule.any?
    assert Status.any?
  end

  test "seeding does nothing at all in production" do
    tracked = [ User, Organization, Team, Status, StatusCode, Schedule, ScheduleBlock, TeamAccess ]
    Organization.destroy_all
    assert_equal [ 0 ] * tracked.size, tracked.map(&:count), "starting empty"
    out, = run_seeds("production")
    assert_equal [ 0 ] * tracked.size, tracked.map(&:count)
    assert_match(/Skipping db\/seeds\.rb in production/, out)
  end
end
