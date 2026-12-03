namespace :coverline do
  desc "Development only: create a fresh webhook API key for the first organization and print it"
  task dev_api_key: :environment do
    abort "Not in production." if Rails.env.production?
    org = Organization.first or abort "No organization. Run bin/rails db:seed first."
    puts org.generate_api_key!
    warn "(That key replaced any previous one for #{org.name}.)"
  end

  desc "Create the first organization and Super User on an empty database (values come from COVERLINE_* environment variables)"
  task create_super_user: :environment do
    result = Setup::FirstSuperUser.call
    abort result.errors.join("\n") unless result.ok?
    puts "Created #{result.user.organization.name} and Super User #{result.user.full_name} <#{result.user.email_address}>."
    puts "Sign in at /session/new, then delete COVERLINE_SUPER_PASSWORD from the environment."
  end
end
