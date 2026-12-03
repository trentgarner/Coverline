# What a board row shows and carries to the browser. The numbers come from Adherence::Calculator; nothing is worked
# out here beyond layout.
module BoardHelper
  SCHEDULED_LABELS = { "working" => "Working", "break" => "Break", "lunch" => "Lunch", "meeting" => "Meeting",
                       "pto" => "PTO", "vto" => "VTO", "off" => "Off" }.freeze

  def epoch_ms(seconds) = seconds.to_i * 1000

  def scheduled_label(report)
    report.scheduled_now ? SCHEDULED_LABELS.fetch(report.scheduled_now, report.scheduled_now.humanize) : "—"
  end

  # 24120 seconds -> "6h 42m"; 2700 -> "45m"
  def hours_minutes(seconds)
    total = (seconds.to_i / 60)
    hours, minutes = total.divmod(60)
    hours.positive? ? "#{hours}h #{minutes.to_s.rjust(2, '0')}m" : "#{minutes}m"
  end

  def percent_text(value) = value.nil? ? "—" : "#{number_with_precision(value, precision: 1, strip_insignificant_zeros: true)}%"

  # The schedule for the tracker: start, end and blocks, in milliseconds.
  def schedule_data(row)
    window = row.window
    return nil unless window
    { start: epoch_ms(window.start), end: epoch_ms(window.finish), blocks: window.blocks.map { |b| [ epoch_ms(b.from), epoch_ms(b.to), b.category ] } }
  end

  # The red markers the tracker draws: a gap for late and for left early, and the whole shift when absent.
  def markers_data(row)
    report = row.report
    { late: report.late&.map { |t| epoch_ms(t) }, early: report.early&.map { |t| epoch_ms(t) }, absent: report.absent }
  end

  # Where the logged-in time that didn't count toward CFT went, as [[name, minutes], ...] (whole minutes).
  def breakdown_data(report) = report.breakdown.map { |name, seconds| [ name, (seconds / 60.0).round ] }

  # Small icons on the row for the other flags (plan section 6), each with a plain-words tooltip.
  FLAG_ICONS = { "long_break" => [ "☕", "Long break" ], "long_lunch" => [ "🍽️", "Long lunch" ],
                 "unscheduled_logout" => [ "🚪", "Went offline while scheduled to work" ],
                 "out_of_adherence" => [ "⚠️", "Out of adherence" ] }.freeze

  def flag_icons(report)
    FLAG_ICONS.filter_map do |kind, (icon, label)|
      found = report.flags.select { |f| f.kind == kind }
      next if found.empty?
      count = found.size > 1 ? " ×#{found.size}" : ""
      tag.span("#{icon}#{count}", class: "board-flag", title: "#{label}#{count}", "aria-label": "#{label}#{count}")
    end.join.html_safe
  end

  # The data-* attributes the board's JavaScript reads from a row.
  def row_data(row)
    report = row.report
    user = row.user
    status = row.status
    {
      user_id: user.id, team_id: user.team_id, name: user.full_name.downcase, display_name: user.full_name, href: agent_path(user),
      status_id: status&.id, status_order: status&.sort_order,
      since: row.run_started_at ? epoch_ms(row.run_started_at.to_f) : "",
      events: row.events.map { |e| [ epoch_ms(e.started_at.to_f), (e.ended_at ? epoch_ms(e.ended_at.to_f) : nil), e.status_id ] }.to_json,
      schedule: schedule_data(row).to_json, markers: markers_data(row).to_json,
      logged_s: report.logged_seconds, cft_s: report.cft_seconds, cft_pct: report.cft_percent, cft_below: report.cft_below ? 1 : 0, cft_gap: report.cft_gap,
      sched_s: report.scheduled_seconds, adh_s: report.adherent_seconds, adh_pct: report.adherence_percent,
      excluded: report.excluded, tst_state: report.tst_state, tst_target_s: report.tst_target_seconds,
      finished: report.finished ? 1 : 0, end_of_day: report.end_of_day? ? 1 : 0,
      out_now: report.out_now ? 1 : 0, late: report.late ? 1 : 0, early: report.early ? 1 : 0, absent: report.absent ? 1 : 0,
      breakdown: breakdown_data(report).to_json
    }.transform_values { |value| value.nil? ? "" : value }
  end

  # One sentence per flag, for the agent page.
  def flag_sentence(flag)
    at = Time.at(flag.occurred_at).in_time_zone.strftime("%-I:%M %p")
    case flag.kind
    when "late_login" then "Late login: #{flag.minutes} min after shift start (shift began #{at})"
    when "early_logout" then "Left early at #{at}: #{flag.minutes} min before the end of the shift"
    when "long_break" then "Long break from #{at}: #{flag.minutes} min in total"
    when "long_lunch" then "Long lunch from #{at}: #{flag.minutes} min in total"
    when "unscheduled_logout" then "Went offline at #{at} while scheduled to work (#{flag.minutes} min so far)"
    when "out_of_adherence" then "Out of adherence from #{at}: #{flag.minutes} min"
    else flag.kind.humanize
    end
  end

  TST_STATE_TEXT = { met: "target met", on_track: "can still reach the target", cannot_reach: "can't reach the target now",
                     short: "finished short of the target", none: "no schedule today", excluded: "not counted today" }.freeze

  def tst_state_text(report) = TST_STATE_TEXT.fetch(report.tst_state, report.tst_state.to_s.humanize)
end
