require "test_helper"

class Setup::FirstSuperUserTest < ActiveSupport::TestCase
  # A made-up password for these tests only.
  ENV_VALUES = { "COVERLINE_ORG_NAME" => "Test Company", "COVERLINE_FIRST_NAME" => "Pat", "COVERLINE_LAST_NAME" => "Example",
                 "COVERLINE_SUPER_EMAIL" => "Pat@Example.test", "COVERLINE_SUPER_PASSWORD" => "test-only-password-1" }.freeze

  setup do
    Organization.destroy_all   # an empty database, like a new production one
  end

  test "creates the organization and a Super User who can sign in" do
    result = Setup::FirstSuperUser.call(ENV_VALUES)
    assert result.ok?, result.errors.to_sentence
    user = result.user.reload
    assert_equal [ "super_user", "Pat Example", "pat@example.test", "Test Company", "America/New_York" ],
                 [ user.role, user.full_name, user.email_address, user.organization.name, user.organization.timezone ]
    assert user.active
    assert_nil user.team
    assert User.authenticate_by(email_address: "pat@example.test", password: "test-only-password-1")
    assert_equal 1, User.count
    assert_equal 1, Organization.count
  end

  test "the organization's time zone can be chosen" do
    result = Setup::FirstSuperUser.call(ENV_VALUES.merge("COVERLINE_ORG_TIMEZONE" => "America/Denver"))
    assert_equal "America/Denver", result.user.organization.timezone
  end

  test "the password is stored only as a digest" do
    user = Setup::FirstSuperUser.call(ENV_VALUES).user.reload
    assert_not_includes user.attributes.values.map(&:to_s).join(" "), "test-only-password-1"
  end

  test "names every missing variable, never a value, and creates nothing" do
    result = Setup::FirstSuperUser.call(ENV_VALUES.except("COVERLINE_SUPER_PASSWORD", "COVERLINE_ORG_NAME"))
    assert_not result.ok?
    assert_equal [ "Set these environment variables first: COVERLINE_ORG_NAME, COVERLINE_SUPER_PASSWORD" ], result.errors
    assert_equal [ 0, 0 ], [ User.count, Organization.count ]
  end

  test "blank values count as missing" do
    result = Setup::FirstSuperUser.call(ENV_VALUES.merge("COVERLINE_FIRST_NAME" => "  "))
    assert_equal [ "Set these environment variables first: COVERLINE_FIRST_NAME" ], result.errors
  end

  test "a bad password, email or time zone is reported and nothing is created" do
    [ { "COVERLINE_SUPER_PASSWORD" => "short" }, { "COVERLINE_SUPER_EMAIL" => "not-an-email" },
      { "COVERLINE_ORG_TIMEZONE" => "Mars/Olympus" } ].each do |bad|
      result = Setup::FirstSuperUser.call(ENV_VALUES.merge(bad))
      assert_not result.ok?, bad.keys.first
      assert_not_includes result.errors.join(" "), "test-only-password-1"
      assert_equal [ 0, 0 ], [ User.count, Organization.count ], bad.keys.first
    end
  end

  test "refuses once a Super User exists" do
    assert Setup::FirstSuperUser.call(ENV_VALUES).ok?
    again = Setup::FirstSuperUser.call(ENV_VALUES.merge("COVERLINE_SUPER_EMAIL" => "second@example.test", "COVERLINE_ORG_NAME" => "Another"))
    assert_not again.ok?
    assert_equal [ "A Super User already exists. Nothing was changed." ], again.errors
    assert_equal [ 1, 1 ], [ User.count, Organization.count ]
  end
end
