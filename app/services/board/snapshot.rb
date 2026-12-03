module Board
  # Everything one board row needs, computed for many agents with a handful of queries (events, schedules,
  # absences). Times are real instants; the page shows them in the organization's time zone, and "today" is the
  # calendar day there.
  class Snapshot
    # How far back we look for an agent's current "run" of one status. Long enough that an
    # overnight Offline reads right; a run older than this simply measures from the window.
    WINDOW = 36.hours

    # report is the day's numbers (Adherence::Calculator::Report); window is the schedule as real instants (or nil);
    # day_start is midnight in the organization's time zone.
    Row = Struct.new(:user, :event, :status, :run_started_at, :logged_in_at, :events, :report, :window, :absence, :day_start, keyword_init: true) do
      def current? = event.present?
    end

    # users: the agents to show (all in one organization). Returns one Row per user (agents with no events get an empty row).
    def self.rows_for(users, now: Time.current)
      users = users.to_a
      return [] if users.empty?
      organization = users.first.organization
      zone = ActiveSupport::TimeZone[organization.timezone] || ActiveSupport::TimeZone["UTC"]
      day_start = now.in_time_zone(zone).beginning_of_day
      day_end = day_start + 1.day
      ids = users.map(&:id)
      events = StatusEvent.where(user_id: ids).overlapping(now - WINDOW, now + 1.minute).includes(:status).in_order.group_by(&:user_id)
      schedules = Schedule.where(user_id: ids, date: day_start.to_date).includes(:blocks).index_by(&:user_id)
      absences = Absence.where(user_id: ids, date: day_start.to_date).index_by(&:user_id)
      targets = organization.targets

      users.map do |user|
        mine = events[user.id] || []
        current = mine.last if mine.last&.ended_at.nil?
        today = mine.select { |e| e.ended_at.nil? || e.ended_at > day_start }
        window = Adherence::ScheduleWindow.for(schedules[user.id], zone: zone, day_end: day_end)
        report = Adherence::Calculator.call(day_start: day_start, day_end: day_end, now: now, events: today, shift: window,
                                            absence: absences[user.id], targets: targets)
        Row.new(user: user, event: current, status: current&.status, run_started_at: run_start(mine, current),
                logged_in_at: today.find { |e| e.status.category != "offline" }&.started_at, events: today,
                report: report, window: window, absence: absences[user.id], day_start: day_start)
      end
    end

    # When did the current run of this status begin? (Contiguous events with the same status count as one run.)
    def self.run_start(events, current)
      return nil unless current
      start = current.started_at
      events.reverse.drop(1).each do |earlier|
        break unless earlier.status_id == current.status_id
        start = earlier.started_at
      end
      start
    end
  end
end
