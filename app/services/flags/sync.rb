module Flags
  # Makes the flags table match what Flags::Evaluator found for one agent's day: new findings are added, ones that no
  # longer apply (they came back, a target changed) are removed, and a growing one (a break still running) gets its
  # minutes updated. Only that day's flags are touched.
  class Sync
    def self.call(user, found, day_start:, day_end:) = new(user, found, day_start, day_end).call

    def initialize(user, found, day_start, day_end)
      @user = user
      @found = found.index_by { |flag| [ flag.kind, flag.occurred_at ] }
      @range = day_start...day_end
    end

    def call
      Flag.transaction do
        existing = @user.flags.where(occurred_at: @range).index_by { |flag| [ flag.kind, flag.occurred_at.to_i ] }
        existing.each { |key, flag| flag.destroy! unless @found.key?(key) }
        @found.each do |(kind, at), finding|
          flag = existing[[ kind, at ]] || @user.flags.new(kind: kind, occurred_at: Time.at(at))
          flag.assign_attributes(minutes: finding.minutes, status_event_id: finding.status_event_id)
          flag.save! if flag.new_record? || flag.changed?
        end
      end
    rescue ActiveRecord::RecordNotUnique
      nil # another process saved the same flag a moment ago; the next pass will square it up
    end
  end
end
