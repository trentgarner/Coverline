module Flags
  # Reads one agent's day (an Adherence::Timeline) and says what happened: the flags to record, the red markers the
  # schedule tracker draws (late, left early), whether an automatic absence is due, and whether they're out of
  # adherence right now. Plain Ruby with no database access: the maths is the product (plan section 6).
  class Evaluator
    # occurred_at is whole seconds since the epoch.
    Flag = Struct.new(:kind, :occurred_at, :minutes, :status_event_id, keyword_init: true)
    # late / early are [from, to] pairs (epoch seconds) or nil. login_at is when they were first there for the shift.
    Findings = Struct.new(:flags, :late, :early, :absence_due, :login_at, :out_now, :out_seconds, keyword_init: true)

    def self.call(**args) = new(**args).call

    # targets: anything responding to the Organization::Targets readers. judged: false for an agent who is absent or on
    # a full day off, so they aren't flagged for lateness or adherence (long breaks and lunches still are).
    def initialize(timeline:, targets:, judged: true)
      @tl = timeline
      @targets = targets
      @judged = judged
    end

    def call
      findings = Findings.new(flags: long_stay_flags, absence_due: false, out_now: false, out_seconds: 0)
      return findings if !@tl.scheduled? || @tl.full_day_off?

      findings.login_at = login_at
      findings.absence_due = login_at.nil? && @tl.horizon >= @tl.effective_start + @targets.absence_after_minutes * 60
      return findings unless @judged

      late(findings)
      left_early(findings)
      unscheduled_logouts(findings)
      out_of_adherence(findings)
      findings
    end

    private

    # --- breaks and lunches that ran long (the limit is set on each status) ---

    def long_stay_flags
      runs = @tl.actual.chunk_while { |a, b| a.to == b.from && a.status.id == b.status.id }
      runs.filter_map do |run|
        status = run.first.status
        limit = status.time_limit_minutes
        next unless limit && %w[break lunch].include?(status.category)
        length = run.last.to - run.first.from
        next unless length > limit * 60
        Flag.new(kind: "long_#{status.category}", occurred_at: run.first.from + limit * 60, minutes: length / 60,
                 status_event_id: run.first.event.id)
      end
    end

    # --- arriving ---

    # When the agent was first there for the shift: at the start if already logged in, otherwise when they first logged in.
    def login_at
      return @login_at if defined?(@login_at)
      start = @tl.effective_start
      @login_at = if @tl.logged_runs.any? { |from, to| from <= start && to > start }
        start
      else
        @tl.logged_runs.map(&:first).find { |from| from > start }
      end
    end

    def late(findings)
      start = @tl.effective_start
      arrived = login_at || @tl.horizon
      return unless arrived > start && arrived - start > @targets.late_grace_minutes * 60
      findings.late = [ start, arrived ]
      findings.flags << Flag.new(kind: "late_login", occurred_at: start, minutes: (arrived - start) / 60)
    end

    # --- leaving ---

    # Went offline before the end of the shift (less the grace) and hasn't come back. During the shift a logout that
    # starts inside a scheduled break, lunch or meeting isn't counted yet: they may be back.
    def left_early(findings)
      last = @tl.logged_runs.last
      return unless login_at && last
      logout = last[1]
      return unless logout < @tl.horizon
      finish = @tl.effective_end
      return unless logout < finish - @targets.early_leave_grace_minutes * 60
      return unless @tl.now >= finish || @tl.expected_at(logout) == "working"
      findings.early = [ logout, finish ]
      findings.flags << Flag.new(kind: "early_logout", occurred_at: logout, minutes: (finish - logout) / 60)
    end

    # Went offline mid-shift while scheduled to be working.
    def unscheduled_logouts(findings)
      runs = @tl.logged_runs
      runs.each_with_index do |(_, to), index|
        next if to >= @tl.horizon || to < @tl.effective_start || to >= @tl.effective_end
        next unless @tl.expected_at(to) == "working"
        back = runs[index + 1]&.first || @tl.horizon
        findings.flags << Flag.new(kind: "unscheduled_logout", occurred_at: to, minutes: (back - to) / 60)
      end
    end

    # --- adherence ---

    # Each unbroken stretch of doing something other than what was scheduled, longer than the grace, is a flag. If the
    # latest one is still going, the agent is out of adherence now (and for how long).
    def out_of_adherence(findings)
      stretches = []
      @tl.pieces.each do |piece|
        if @tl.counted?(piece) && !@tl.adherent?(piece)
          stretches.last && stretches.last[1] == piece.from ? stretches.last[1] = piece.to : stretches << [ piece.from, piece.to ]
        end
      end
      grace = @targets.out_of_adherence_grace_minutes * 60
      stretches.each do |from, to|
        findings.flags << Flag.new(kind: "out_of_adherence", occurred_at: from, minutes: (to - from) / 60) if to - from > grace
      end
      latest = stretches.last
      return unless latest && latest[1] == @tl.horizon && @tl.horizon == @tl.now && latest[1] - latest[0] > grace
      return unless %w[working break lunch meeting].include?(@tl.expected_at(@tl.now)) # nothing is scheduled at this instant
      findings.out_now = true
      findings.out_seconds = latest[1] - latest[0]
    end
  end
end
