class Organization < ApplicationRecord
  has_many :teams, dependent: :destroy
  has_many :users, dependent: :destroy

  has_many :statuses, dependent: :destroy
  has_many :unmatched_events, dependent: :destroy

  UNMAPPED_NAME = "Unmapped".freeze

  # How long a scheduled break or lunch is unless an admin says otherwise (minutes).
  BLOCK_LENGTH_DEFAULTS = { "break" => 15, "lunch" => 60 }.freeze
  BLOCK_LENGTH_RANGE = (1..240)

  # Plan sections 6 and 7: the targets and grace periods an Admin can change under Settings. Minutes unless noted.
  TARGET_DEFAULTS = { tst_minutes: 480, cft_percent: 80, late_grace_minutes: 3, early_leave_grace_minutes: 3,
                      absence_after_minutes: 60, out_of_adherence_grace_minutes: 5 }.freeze
  TARGET_LIMITS = { tst_minutes: 30..1440, cft_percent: 1..100, late_grace_minutes: 0..240, early_leave_grace_minutes: 0..240,
                    absence_after_minutes: 1..720, out_of_adherence_grace_minutes: 0..240 }.freeze
  TARGET_LABELS = { tst_minutes: "TST target", cft_percent: "CFT target", late_grace_minutes: "Late login grace",
                    early_leave_grace_minutes: "Left early grace", absence_after_minutes: "Absent after",
                    out_of_adherence_grace_minutes: "Out of adherence grace" }.freeze
  # Lateness is counted in whole minutes, so a grace of 3 allows up to 3 minutes 59 seconds (4:00 is late).
  Targets = Data.define(*TARGET_DEFAULTS.keys) do
    def late_allowance_seconds = late_grace_minutes * 60 + 59
    def early_leave_allowance_seconds = early_leave_grace_minutes * 60 + 59
  end

  validates :name, presence: true
  validates :timezone, inclusion: { in: ->(_) { ActiveSupport::TimeZone.all.map { |z| z.tzinfo.name } }, message: "isn't a known time zone" }

  # --- Phone-system API key (section 5): only a digest is kept, so a key can't be read back. ---

  # Creates a new key, replacing any old one, and returns it. This is the only time it is available.
  def generate_api_key!
    key = "cvl_#{SecureRandom.urlsafe_base64(32)}"
    update!(settings: settings.merge("api_key_digest" => self.class.digest_key(key), "api_key_prefix" => key.first(8),
                                     "api_key_created_at" => Time.current.iso8601))
    key
  end

  def api_key? = settings["api_key_digest"].present?
  def api_key_prefix = settings["api_key_prefix"]
  def api_key_created_at = settings["api_key_created_at"]&.then { |t| Time.zone.parse(t) }

  def self.digest_key(key) = Digest::SHA256.hexdigest(key.to_s)

  def self.find_by_api_key(key)
    return nil if key.blank?
    where("settings ->> 'api_key_digest' = ?", digest_key(key)).first
  end

  # The catch-all status for phone codes nobody has mapped yet. Created the first time it is needed.
  def unmapped_status
    existing = statuses.find_by(id: settings["unmapped_status_id"])
    return existing if existing
    status = statuses.find_or_create_by!(name: UNMAPPED_NAME) do |s|
      s.category = "other"
      s.color = "#ffc107"
      s.sort_order = (statuses.maximum(:sort_order) || 0) + 1
    end
    update!(settings: settings.merge("unmapped_status_id" => status.id))
    status
  end

  def unmapped_status?(status) = status.id == settings["unmapped_status_id"]

  # --- Schedule defaults: each company decides how long a break and a lunch are. ---

  def block_lengths = BLOCK_LENGTH_DEFAULTS.merge(settings.fetch("block_minutes", {}).slice(*BLOCK_LENGTH_DEFAULTS.keys))

  def update_block_lengths(break_minutes:, lunch_minutes:)
    lengths = { "break" => break_minutes, "lunch" => lunch_minutes }.transform_values { |v| Integer(v.to_s, exception: false) }
    unless lengths.values.all? { |v| v && BLOCK_LENGTH_RANGE.cover?(v) }
      errors.add(:base, "Break and lunch lengths must be whole minutes from #{BLOCK_LENGTH_RANGE.min} to #{BLOCK_LENGTH_RANGE.max}.")
      return false
    end
    update(settings: settings.merge("block_minutes" => lengths))
  end

  # --- Targets and grace periods (TST, CFT, late / early / absent / out of adherence) ---

  def targets
    saved = settings.fetch("targets", {})
    Targets.new(**TARGET_DEFAULTS.to_h { |key, default| [ key, saved.fetch(key.to_s, default) ] })
  end

  # values: tst_hours (may be a decimal, like 7.5) plus the other keys of TARGET_DEFAULTS, as typed.
  # Saves nothing unless every value is valid.
  def update_targets(values)
    values = values.to_h.symbolize_keys
    parsed = TARGET_DEFAULTS.keys.to_h do |key|
      raw = key == :tst_minutes ? Float(values[:tst_hours].to_s, exception: false)&.*(60)&.round : Integer(values[key].to_s, exception: false)
      [ key, raw ]
    end
    bad = parsed.select { |key, value| value.nil? || !TARGET_LIMITS[key].cover?(value) }.keys
    if bad.any?
      bad.each { |key| errors.add(:base, "#{TARGET_LABELS[key]} #{target_limit_text(key)}.") }
      return false
    end
    update(settings: settings.merge("targets" => parsed.transform_keys(&:to_s)))
  end

  # --- The company time zone: every agent, wherever they work, is scheduled and measured in it ---

  def update_time_zone(name)
    return true if update(timezone: name.to_s)
    restore_attributes
    false
  end

  # "Eastern Time (US & Canada)" for America/New_York, falling back to the zone's own name.
  def time_zone_label = self.class.friendly_zone(timezone)&.name || timezone

  # Several Rails names can share one underlying zone (Osaka, Sapporo and Tokyo are all Asia/Tokyo): prefer the one
  # named for the city in the zone's own name.
  def self.friendly_zone(tzinfo_name)
    candidates = ActiveSupport::TimeZone.all.select { |zone| zone.tzinfo.name == tzinfo_name }
    city = tzinfo_name.to_s.split("/").last.to_s.tr("_", " ")
    candidates.find { |zone| zone.name == city } || candidates.first
  end

  private

  def target_limit_text(key)
    limit = TARGET_LIMITS[key]
    case key
    when :tst_minutes then "must be between #{limit.min / 60.0} and #{limit.max / 60} hours"
    when :cft_percent then "must be a whole percent from #{limit.min} to #{limit.max}"
    else "must be whole minutes from #{limit.min} to #{limit.max}"
    end
  end
end
