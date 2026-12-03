module Adherence
  # One agent's numbers for one day, as of now: TST, CFT, adherence, what they should be doing, and the markers
  # (plan sections 4 and 6). Plain Ruby, no database access, all arithmetic in whole seconds.
  #
  #   Adherence::Calculator.call(day_start:, day_end:, now:, events:, shift:, absence:, targets:)
  #
  # events respond to started_at, ended_at, id and status (category, productive, counts_toward_cft, name, id,
  # time_limit_minutes). shift is an Adherence::ScheduleWindow or nil. absence is a record or nil. targets is an
  # Organization::Targets. The "day" is the calendar day in the organization's time zone.
  class Calculator
    Report = Struct.new(
      :scheduled, :shift, :excluded,                                  # excluded: nil, :absent or :full_day_off
      :logged_seconds, :cft_seconds, :cft_percent, :cft_below, :cft_gap, :breakdown,
      :tst_target_seconds, :tst_reduced, :tst_state, :finished,       # tst_state: :none :excluded :met :on_track :cannot_reach :short
      :scheduled_seconds, :adherent_seconds, :adherence_percent, :scheduled_now,
      :out_now, :out_seconds, :late, :early, :absent, :absence_due, :login_at, :flags,
      keyword_init: true
    ) do
      def excluded? = !excluded.nil?
      def tst_flagged? = %i[cannot_reach short].include?(tst_state)
      # Done for the day and below a target: the coaching list.
      def end_of_day? = finished && !excluded? && (cft_below || tst_state == :short)
      def flag_kinds = flags.map(&:kind).tally
    end

    def self.call(**args) = new(**args).call

    def initialize(day_start:, day_end:, now:, events:, shift:, absence:, targets:)
      @tl = Timeline.new(day_start: day_start, day_end: day_end, now: now, events: events, shift: shift)
      @absence = absence
      @targets = targets
    end

    def call
      excluded = (:absent if @absence) || (:full_day_off if @tl.full_day_off?)
      findings = Flags::Evaluator.call(timeline: @tl, targets: @targets, judged: excluded.nil?)
      logged = @tl.actual.select(&:logged_in?)
      logged_seconds = logged.sum(&:seconds)
      cft_seconds = logged.select { |i| i.status.counts_toward_cft }.sum(&:seconds)
      scheduled_seconds, adherent_seconds = adherence_seconds

      Report.new(
        scheduled: @tl.scheduled?, shift: @tl.shift, excluded: excluded,
        logged_seconds: logged_seconds, cft_seconds: cft_seconds,
        cft_percent: logged_seconds.zero? ? nil : (cft_seconds * 100.0 / logged_seconds).round(1),
        cft_below: below_cft?(excluded, cft_seconds, logged_seconds),
        cft_gap: below_cft?(excluded, cft_seconds, logged_seconds) ? (@targets.cft_percent - cft_seconds * 100.0 / logged_seconds).round(1) : nil,
        breakdown: breakdown(logged),
        tst_target_seconds: tst_target_seconds, tst_reduced: tst_reduced_by_allowances?, tst_state: tst_state(excluded, logged_seconds), finished: finished?(excluded),
        scheduled_seconds: scheduled_seconds, adherent_seconds: adherent_seconds,
        adherence_percent: scheduled_seconds.zero? ? nil : (adherent_seconds * 100.0 / scheduled_seconds).round(1),
        scheduled_now: scheduled_now,
        out_now: excluded.nil? && findings.out_now, out_seconds: excluded.nil? ? findings.out_seconds : 0,
        late: findings.late, early: findings.early, absent: !@absence.nil?, absence_due: findings.absence_due,
        login_at: findings.login_at, flags: findings.flags
      )
    end

    private

    # [seconds the agent was scheduled to work so far, seconds of those they spent doing the scheduled thing]
    def adherence_seconds
      counted = @tl.pieces.select { |piece| @tl.counted?(piece) }
      [ counted.sum(&:seconds), counted.select { |piece| @tl.adherent?(piece) }.sum(&:seconds) ]
    end

    # Below the CFT target as soon as it drops under, and back off the list if they recover. Compared as whole numbers
    # (seconds x 100) so there is no rounding at the boundary.
    def below_cft?(excluded, cft_seconds, logged_seconds)
      excluded.nil? && logged_seconds.positive? && cft_seconds * 100 < @targets.cft_percent * logged_seconds
    end

    # Where the logged-in time that didn't count toward CFT went, biggest first: [[status name, seconds], ...]
    def breakdown(logged)
      logged.reject { |i| i.status.counts_toward_cft }.group_by { |i| i.status.name }
            .map { |name, intervals| [ name, intervals.sum(&:seconds) ] }.sort_by { |name, seconds| [ -seconds, name ] }
    end

    # The TST an agent must reach today. Start from the target less any PTO / VTO (time they weren't scheduled to be there).
    # An agent may start up to the late allowance after the shift begins and leave up to the early allowance before it
    # ends, so if the schedule is so short that even that couldn't reach the target, they must reach whatever the
    # schedule allows (the shift less time off and both allowances).
    def tst_target_seconds
      return nil unless @tl.scheduled? && !@tl.clipped?
      [ [ tst_wanted_seconds, tst_least_possible_seconds ].min, 0 ].max
    end

    # True when the allowances (not just PTO / VTO) are what brought the required TST below the target.
    def tst_reduced_by_allowances?
      @tl.scheduled? && !@tl.clipped? && tst_least_possible_seconds < tst_wanted_seconds
    end

    def tst_wanted_seconds = @targets.tst_minutes * 60 - @tl.off_seconds

    def tst_least_possible_seconds
      (@tl.shift.finish - @tl.shift.start) - @tl.off_seconds - @targets.late_allowance_seconds - @targets.early_leave_allowance_seconds
    end

    def finished?(excluded)
      @tl.scheduled? && !@tl.clipped? && excluded.nil? && @tl.now >= @tl.effective_end
    end

    # TST can only be judged once the day is over, so before that the state says whether the target can still be reached.
    def tst_state(excluded, logged_seconds)
      return :excluded unless excluded.nil?
      return :none unless @tl.scheduled? && !@tl.clipped?
      target = tst_target_seconds
      return :met if logged_seconds >= target
      return :short if finished?(excluded)
      logged_seconds + remaining_scheduled_seconds < target ? :cannot_reach : :on_track
    end

    # Scheduled working time still ahead of now (time off isn't time they can log in for).
    def remaining_scheduled_seconds
      return 0 if @tl.now >= @tl.shift.finish
      from = [ @tl.now, @tl.shift.start ].max
      span = @tl.shift.finish - from
      span - @tl.off_blocks.sum { |b| [ b.to, from ].max - [ b.from, from ].max }
    end

    def scheduled_now
      return nil unless @tl.scheduled?
      @tl.expected_at(@tl.now) || "off"
    end
  end
end
