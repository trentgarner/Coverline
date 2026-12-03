module SettingsHelper
  # Every time zone, labeled with its current offset, valued by the name the database stores (America/New_York).
  def time_zone_options(organization)
    zones = ActiveSupport::TimeZone.all.map { |zone| zone.tzinfo.name }.uniq.filter_map { |name| Organization.friendly_zone(name) }
    options = zones.map { |zone| [ "(UTC#{zone.formatted_offset}) #{zone.name}", zone.tzinfo.name ] }
    options << [ organization.timezone, organization.timezone ] unless options.any? { |_, value| value == organization.timezone }
    options
  end
end
