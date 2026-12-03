module Setup
  # Creates the very first organization and Super User on a fresh database (production has no seed data).
  # Nothing here ever prints or stores the password anywhere readable; it only goes into the user's
  # password digest. Refuses to run once any Super User exists, so it can't be used to add one later.
  class FirstSuperUser
    ENV_NAMES = {
      organization_name: "COVERLINE_ORG_NAME",
      first_name: "COVERLINE_FIRST_NAME",
      last_name: "COVERLINE_LAST_NAME",
      email_address: "COVERLINE_SUPER_EMAIL",
      password: "COVERLINE_SUPER_PASSWORD"
    }.freeze
    TIMEZONE_ENV = "COVERLINE_ORG_TIMEZONE".freeze
    DEFAULT_TIMEZONE = "America/New_York".freeze

    Result = Struct.new(:user, :errors) do
      def ok? = errors.empty?
    end

    def self.call(env = ENV) = new(env).call

    def initialize(env)
      @env = env
    end

    def call
      return failure("A Super User already exists. Nothing was changed.") if User.super_user.exists?

      values = ENV_NAMES.transform_values { |name| @env[name].to_s.strip }
      missing = ENV_NAMES.select { |key, _| values[key].blank? }.values
      return failure("Set these environment variables first: #{missing.join(', ')}") if missing.any?

      org = Organization.new(name: values[:organization_name], timezone: @env[TIMEZONE_ENV].presence || DEFAULT_TIMEZONE)
      user = User.new(organization: org, role: "super_user", first_name: values[:first_name], last_name: values[:last_name],
                      email_address: values[:email_address], password: values[:password])
      problems = (org.valid? ? [] : org.errors.full_messages) + (user.valid? ? [] : user.errors.full_messages)
      return Result.new(nil, problems.uniq) if problems.any?

      User.transaction do
        org.save!
        user.save!
      end
      Result.new(user, [])
    end

    private

    def failure(message) = Result.new(nil, [ message ])
  end
end
