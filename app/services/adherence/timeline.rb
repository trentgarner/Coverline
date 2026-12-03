module Adherence
  # One agent's day laid out as numbers: when each status started and stopped, and what was scheduled.
  # Every time is whole seconds since the epoch, so the maths is exact. Nothing here touches the database.
  class Timeline
    OFF = %w[pto vto].freeze # time off: not scheduled to work

    # One stretch of one status, cut to the part inside the day and before now.
    Interval = Struct.new(:from, :to, :event, :status, keyword_init: true) do
      def seconds = to - from
      def logged_in? = status.category != "offline"
    end
    # One stretch where what was scheduled and what the agent was doing both stayed the same.
    Piece = Struct.new(:from, :to, :expected, :interval, keyword_init: true) do
      def seconds = to - from
    end

    attr_reader :day_start, :now, :horizon, :shift, :actual

    # shift is an Adherence::ScheduleWindow or nil. events respond to started_at, ended_at, id and status.
    def initialize(day_start:, day_end:, now:, events:, shift:)
      @day_start = day_start.to_i
      @now = now.to_i
      @horizon = [ @now, day_end.to_i ].min # time only counts up to here
      @shift = shift
      @actual = events.filter_map { |event| interval_for(event) }.sort_by(&:from)
    end

    def scheduled? = !shift.nil?

    # A shift that runs past midnight is only measured up to midnight, so it can't be held to a whole day's TST target.
    def clipped? = scheduled? && shift.respond_to?(:clipped) && shift.clipped ? true : false

    # --- what the agent actually did ---

    # Unbroken stretches of being logged in (any status except offline), as [from, to] pairs.
    def logged_runs
      @logged_runs ||= actual.select(&:logged_in?).each_with_object([]) do |interval, runs|
        runs.last && interval.from <= runs.last[1] ? runs.last[1] = [ runs.last[1], interval.to ].max : runs << [ interval.from, interval.to ]
      end
    end

    # --- what was scheduled ---

    def off_blocks = @off_blocks ||= scheduled? ? shift.blocks.select { |b| OFF.include?(b.category) } : []
    def off_seconds = off_blocks.sum { |b| b.to - b.from }

    # The shift with any PTO / VTO at its very start or very end taken off: the times the agent is really expected.
    def effective_start
      @effective_start ||= trim(shift.start) { |t| off_blocks.find { |b| b.from <= t && b.to > t }&.to }
    end

    def effective_end
      @effective_end ||= trim(shift.finish) { |t| off_blocks.find { |b| b.from < t && b.to >= t }&.from }
    end

    def full_day_off? = scheduled? && effective_start >= effective_end

    # What was scheduled at this second: "working", "break", "lunch", "meeting", "pto", "vto", or nil outside the shift.
    def expected_at(second)
      return nil unless scheduled? && second >= shift.start && second < shift.finish
      shift.blocks.find { |b| b.from <= second && second < b.to }&.category || "working"
    end

    # The shift cut into stretches where both the schedule and the agent's status stay the same (up to now).
    def pieces
      @pieces ||= begin
        from = shift&.start
        to = shift && [ shift.finish, horizon ].min
        if from.nil? || to <= from
          []
        else
          points = [ from, to ] + shift.blocks.flat_map { |b| [ b.from, b.to ] } + actual.flat_map { |i| [ i.from, i.to ] }
          points = points.select { |p| p >= from && p <= to }.uniq.sort
          points.each_cons(2).map do |a, b|
            Piece.new(from: a, to: b, expected: expected_at(a), interval: actual.find { |i| i.from <= a && a < i.to })
          end
        end
      end
    end

    # Does what the agent was doing match what they were scheduled for? Working takes any productive status;
    # a break, lunch or meeting takes a status of that kind. Time off and time outside the shift isn't judged.
    def counted?(piece) = %w[working break lunch meeting].include?(piece.expected)

    def adherent?(piece)
      return false unless piece.interval
      status = piece.interval.status
      piece.expected == "working" ? status.productive : status.category == piece.expected
    end

    private

    def interval_for(event)
      from = [ event.started_at.to_i, day_start ].max
      to = [ (event.ended_at || Time.at(now)).to_i, horizon ].min
      # A status that began this very second has no length yet, but the agent is in it now, so it is kept.
      Interval.new(from: from, to: to, event: event, status: event.status) if to >= from
    end

    def trim(time)
      while (moved = yield(time))
        time = moved
      end
      time
    end
  end
end
