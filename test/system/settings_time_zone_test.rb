require "application_system_test_case"

# The company time zone picker, in a real browser, including the "this moves every schedule" confirmation.
class SettingsTimeZoneTest < ApplicationSystemTestCase
  test "an admin picks the company time zone, confirms, and every page then shows it" do
    sign_in_through_browser(admin)
    visit settings_path
    assert_selector "#company-zone", text: "CST"
    find("#time_zone option[value='America/New_York']").select_option
    dismiss_confirm { click_button "Save time zone" }                          # changing their mind leaves it alone
    assert_equal "America/Chicago", organizations(:summit).reload.timezone
    accept_confirm("Change the company time zone? Every schedule will move with it.") { click_button "Save time zone" }
    assert_text "The company time zone is now Eastern Time (US & Canada)."
    assert_selector "#company-zone", text: /\AE[SD]T\z/
    assert_equal "America/New_York", organizations(:summit).reload.timezone
    assert_selector "#time_zone option[selected][value='America/New_York']"
  end

  test "managers don't get a Settings page at all" do
    sign_in_through_browser(manager)
    assert_no_link "Settings"
    visit settings_path
    assert_no_selector "#time-zone-form"
  end
end
