module Schedules
  # Puts one shift, with its breaks, lunches, meetings and time off, onto every chosen agent for every
  # chosen day, replacing whatever was on those days. All or nothing: if anything is wrong, nothing is saved.
  #
  #   Schedules::Apply.call(users: [alex], dates: [Date.new(2026, 11, 2)], shift_start: "09:00", shift_end: "17:30",
  #                         blocks: [{ "category" => "lunch", "start_time" => "12:00", "end_time" => "13:00" }])
  #
  # A block row with full_day set on PTO or VTO spans the whole shift and replaces every other block
  # that day: nobody is scheduled for breaks on a day off.
  class Apply
    Result = Struct.new(:schedules, :errors) do
      def ok? = errors.empty?
    end

    def self.call(**args) = new(**args).call

    def initialize(users:, dates:, shift_start:, shift_end:, blocks: [])
      @users = Array(users)
      @dates = Array(dates).uniq.sort
      @shift_start = shift_start.presence
      @shift_end = shift_end.presence
      @rows = block_rows(blocks)
    end

    def call
      return failure("Choose at least one agent.") if @users.empty?
      return failure("Choose at least one day.") if @dates.empty?

      problems = Schedule.layout_problems(parse_time(@shift_start), parse_time(@shift_end), @rows.map { |row| ScheduleBlock.new(row) })
      return Result.new([], problems) if problems.any?

      saved = []
      failures = []
      Schedule.transaction do
        existing = Schedule.where(user_id: @users.map(&:id), date: @dates).includes(:blocks).index_by { |s| [ s.user_id, s.date ] }
        @users.each do |user|
          @dates.each do |date|
            schedule = existing[[ user.id, date ]] || Schedule.new(user: user, date: date)
            fill(schedule)
            if schedule.save
              saved << schedule
            else
              failures << "#{user.full_name}, #{date.strftime('%a %b %-d')}: #{schedule.errors.full_messages.to_sentence}"
            end
          end
        end
        raise ActiveRecord::Rollback if failures.any?
      end
      Result.new(failures.any? ? [] : saved, failures)
    end

    private

    def failure(message) = Result.new([], [ message ])

    def fill(schedule)
      schedule.shift_start = @shift_start
      schedule.shift_end = @shift_end
      schedule.blocks.each(&:mark_for_destruction)
      @rows.each { |row| schedule.blocks.build(row) }
    end

    # Blank rows are ignored. A full-day PTO/VTO row wins over everything else.
    def block_rows(blocks)
      rows = Array(blocks).map { |b| b.to_h.stringify_keys }
                          .reject { |b| b.values_at("category", "start_time", "end_time").all?(&:blank?) }
      day_off = rows.find { |b| ScheduleBlock::TIME_OFF.include?(b["category"]) && ActiveModel::Type::Boolean.new.cast(b["full_day"]) }
      return [ { category: day_off["category"], start_time: @shift_start, end_time: @shift_end } ] if day_off
      rows.map { |b| { category: b["category"], start_time: b["start_time"].presence, end_time: b["end_time"].presence } }
    end

    def parse_time(value) = ScheduleBlock.new(start_time: value).start_time
  end
end
