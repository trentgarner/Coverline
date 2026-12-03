module Board
  # Pushes board changes to everyone watching, over Turbo Streams.
  #
  # Streams (the page asks for the ones its viewer may see; names are signed, so they can't be guessed):
  #   [organization, :board]  - admins and above: every agent
  #   [team, :board]          - managers: the teams they were granted
  #   [user, :status]         - one person's own page
  class Broadcaster
    # An agent's status changed: swap just their row (a few hundred bytes) on every board that shows them.
    def self.status_changed(user)
      new(user).status_changed
    rescue StandardError => e # a failed broadcast must never lose the event itself
      Rails.logger.error("Board broadcast failed for user #{user.id}: #{e.class}: #{e.message}")
    end

    # The clock moved (every minute) or a setting changed: adherence, TST, CFT, lateness and absences may all have moved
    # with it, so recalculate and swap every agent's row in the organization.
    def self.refresh_organization(organization)
      new(nil).refresh_organization(organization)
    rescue StandardError => e
      Rails.logger.error("Board refresh failed for organization #{organization.id}: #{e.class}: #{e.message}")
    end

    # People or teams were added, moved, renamed or deactivated: have those boards reload (they re-sort themselves).
    def self.roster_changed(organization, *teams)
      Turbo::StreamsChannel.broadcast_refresh_to([ organization, :board ])
      teams.flatten.compact.uniq.each { |team| Turbo::StreamsChannel.broadcast_refresh_to([ team, :board ]) }
    rescue StandardError => e
      Rails.logger.error("Board refresh failed: #{e.class}: #{e.message}")
    end

    def initialize(user)
      @user = user
    end

    def status_changed
      return unless @user.agent? && @user.active?
      Time.use_zone(@user.organization.timezone) do
        row = fresh_rows([ @user ]).first
        replace_row(row)
        Turbo::StreamsChannel.broadcast_refresh_to([ @user, :status ])
      end
    end

    def refresh_organization(organization)
      Time.use_zone(organization.timezone) do
        agents = organization.users.agent.active.includes(:team, :organization)
        fresh_rows(agents).each do |row|
          replace_row(row)
        rescue StandardError => e # one agent's row failing must not stop everyone else's
          Rails.logger.error("Board row failed for user #{row.user.id}: #{e.class}: #{e.message}")
        end
        agents.each { |agent| Turbo::StreamsChannel.broadcast_refresh_to([ agent, :status ]) }
      end
    end

    private

    # Rows for these agents, after saving anything the numbers imply (an automatic absence, the flags).
    def fresh_rows(users) = Adherence::Sync.settle(users)

    def replace_row(row)
      user = row.user
      [ [ user.organization, :board ], (user.team ? [ user.team, :board ] : nil) ].compact.each do |stream|
        Turbo::StreamsChannel.broadcast_replace_to(stream, target: ActionView::RecordIdentifier.dom_id(user, :board_row),
                                                   partial: "board/row", locals: { row: row })
      end
    end
  end
end
