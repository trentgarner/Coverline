module Adherence
  # One agent's scheduled day as real instants (whole seconds since the epoch), for the calendar day being measured.
  # The schedule stores wall-clock times; they're turned into instants in the organization's time zone, so a day with a
  # daylight-saving change comes out the right length. A shift that runs past midnight is cut off at the end of its day.
  class ScheduleWindow
    Block = Struct.new(:category, :from, :to, keyword_init: true)

    attr_reader :start, :finish, :blocks
    # True when the shift runs past midnight and was cut off at the end of its day.
    attr_reader :clipped

    def self.for(schedule, zone:, day_end:)
      new(schedule, zone, day_end.to_i) if schedule
    end

    def initialize(schedule, zone, day_end)
      date = schedule.date
      shift_start = schedule.shift_start
      shift_end = schedule.shift_end
      @start = instant(zone, date, shift_start)
      full_finish = instant(zone, shift_end <= shift_start ? date + 1 : date, shift_end)
      @clipped = full_finish > day_end
      @finish = [ full_finish, day_end ].min
      @blocks = schedule.blocks.filter_map do |block|
        block_date = block.start_time < shift_start ? date + 1 : date
        from = instant(zone, block_date, block.start_time)
        to = instant(zone, block.end_time <= block.start_time ? block_date + 1 : block_date, block.end_time)
        from = [ from, @start ].max
        to = [ to, @finish ].min
        Block.new(category: block.category, from: from, to: to) if to > from
      end.sort_by(&:from)
    end

    private

    def instant(zone, date, wall) = zone.local(date.year, date.month, date.day, wall.hour, wall.min).to_i
  end
end
