module Adherence
  # Saves what the numbers say: creates an automatic absence once nobody has logged in by the threshold, takes it away
  # again when the agent does log in (it then shows as a late login), and keeps the flags table in step.
  class Sync
    # Fresh rows for these agents after saving everything their numbers imply. An absence changes the numbers (an absent
    # agent isn't judged for lateness or adherence), so if one was made or removed the rows are recalculated and the
    # flags saved from the corrected figures.
    def self.settle(users, now: Time.current)
      rows = Board::Snapshot.rows_for(users, now: now)
      2.times do
        return rows unless call(rows)
        rows = Board::Snapshot.rows_for(users, now: now)
      end
      rows
    end

    # Returns true if any absence changed (the rows are then out of date). Flags are saved for the rows whose absence
    # didn't change.
    def self.call(rows) = new(rows).call

    def initialize(rows)
      @rows = rows
    end

    def call
      changed = @rows.select { |row| guard(row) { sync_absence(row) } }
      sync_flags(@rows - changed)
      changed.any?
    end

    private

    def sync_absence(row)
      due = row.report.absence_due
      if due && row.absence.nil?
        Absence.create!(user: row.user, date: row.day_start.to_date, source: "auto")
        true
      elsif !due && row.absence&.auto?
        row.absence.destroy!
        true
      end
    end

    def sync_flags(rows)
      rows.each do |row|
        guard(row) { Flags::Sync.call(row.user, row.report.flags, day_start: row.day_start, day_end: row.day_start + 1.day) }
      end
    end

    # One agent's problem (most likely another process making the same absence a moment ago) must never stop the
    # others from being saved: log it and carry on; the next pass squares it up.
    def guard(row)
      yield
    rescue StandardError => e
      Rails.logger.error("Adherence sync skipped user #{row.user.id}: #{e.class}: #{e.message}")
      nil
    end
  end
end
