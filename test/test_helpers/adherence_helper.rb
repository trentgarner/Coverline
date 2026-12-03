# Builds an agent's day from plain values, so the adherence maths can be checked by hand with no database.
# Every example day is Monday 2026-11-02 in America/Chicago (UTC-6, no daylight-saving change that day).
module AdherenceHelper
  FakeStatus = Struct.new(:id, :name, :category, :productive, :counts_toward_cft, :time_limit_minutes)
  FakeEvent = Struct.new(:id, :started_at, :ended_at, :status)
  Window = Struct.new(:start, :finish, :blocks)

  ZONE = ActiveSupport::TimeZone["America/Chicago"]
  DATE = Date.new(2026, 11, 2)
  STATUSES = {
    available: FakeStatus.new(1, "Available", "ready", true, true, nil),
    on_call: FakeStatus.new(2, "On Call", "on_call", true, true, nil),
    wrap_up: FakeStatus.new(3, "Wrap Up", "wrap_up", true, false, nil),
    break: FakeStatus.new(4, "Break", "break", false, false, 15),
    lunch: FakeStatus.new(5, "Lunch", "lunch", false, false, 60),
    meeting: FakeStatus.new(6, "Meeting", "meeting", false, false, nil),
    training: FakeStatus.new(7, "Training", "other", false, false, nil),
    offline: FakeStatus.new(8, "Offline", "offline", false, false, nil)
  }.freeze
  USUAL_BLOCKS = [ [ "break", "10:30", "10:45" ], [ "lunch", "12:00", "13:00" ], [ "break", "15:00", "15:15" ] ].freeze

  # "09:30" or "09:30:15" on the given day (default the usual Monday), in the organization's zone.
  def at(clock, date = DATE)
    hour, minute, second = clock.split(":").map(&:to_i)
    ZONE.local(date.year, date.month, date.day, hour, minute, second || 0)
  end

  # [[:available, "09:00", "10:30"], [:break, "10:30", nil]] -> events (a nil end is the current status)
  def events_for(*spec)
    spec.each_with_index.map { |(status, from, to), i| FakeEvent.new(i + 1, at(from), to && at(to), STATUSES.fetch(status)) }
  end

  def window(start: "09:00", finish: "17:00", blocks: USUAL_BLOCKS)
    Window.new(at(start).to_i, at(finish).to_i, blocks.map { |c, from, to| Adherence::ScheduleWindow::Block.new(category: c, from: at(from).to_i, to: at(to).to_i) })
  end

  def targets(**overrides) = Organization::Targets.new(**Organization::TARGET_DEFAULTS.merge(overrides))

  def report(events:, now:, shift: window, absence: nil, targets: targets(), day: DATE)
    Adherence::Calculator.call(day_start: at("00:00", day), day_end: at("00:00", day + 1), now: at(now, day),
                               events: events, shift: shift, absence: absence, targets: targets)
  end

  def flags_of(report, kind) = report.flags.select { |f| f.kind == kind }
  def minutes(seconds) = seconds / 60
end
