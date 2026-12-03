module Board
  # Runs every minute (config/recurring.yml). The clock moving is itself a change: adherence, TST and CFT grow, a late
  # login becomes an absence, a break runs long. This recalculates every organization and updates open boards.
  class TickJob < ApplicationJob
    def perform
      Organization.find_each { |organization| Board::Broadcaster.refresh_organization(organization) }
    end
  end
end
