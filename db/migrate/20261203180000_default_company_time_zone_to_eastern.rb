class DefaultCompanyTimeZoneToEastern < ActiveRecord::Migration[8.1]
  def change
    # New companies start on Eastern Time (US and Canada). Existing companies keep whatever they have; it can be
    # changed under Settings.
    change_column_default :organizations, :timezone, from: "America/Chicago", to: "America/New_York"
  end
end
