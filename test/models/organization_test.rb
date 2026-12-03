require "test_helper"

class OrganizationTest < ActiveSupport::TestCase
  test "generating an API key returns it once and keeps only a digest" do
    org = organizations(:summit)
    assert_not org.api_key?
    key = org.generate_api_key!
    assert_match(/\Acvl_[\w-]{40,}\z/, key)
    assert org.reload.api_key?
    assert_equal key.first(8), org.api_key_prefix
    assert_not_includes org.settings.to_json, key, "the key itself is never stored"
    assert_equal org, Organization.find_by_api_key(key)
  end

  test "a wrong, blank or replaced key finds nothing" do
    org = organizations(:summit)
    old = org.generate_api_key!
    assert_nil Organization.find_by_api_key("cvl_wrong")
    assert_nil Organization.find_by_api_key("")
    assert_nil Organization.find_by_api_key(nil)
    new = org.generate_api_key!
    assert_nil Organization.find_by_api_key(old)
    assert_equal org, Organization.find_by_api_key(new)
  end

  test "keys are per organization" do
    a = organizations(:summit).generate_api_key!
    b = organizations(:other).generate_api_key!
    assert_equal organizations(:summit), Organization.find_by_api_key(a)
    assert_equal organizations(:other), Organization.find_by_api_key(b)
  end

  test "the Unmapped status is created on first use and remembered" do
    org = organizations(:summit)
    assert_nil org.statuses.find_by(name: "Unmapped")
    s = org.unmapped_status
    assert_equal s, org.reload.unmapped_status
    assert org.unmapped_status?(s)
    assert_not org.unmapped_status?(statuses(:available))
    assert_equal 1, org.statuses.where(name: "Unmapped").count
  end

  test "an admin who renames Unmapped doesn't cause a second one to appear" do
    org = organizations(:summit)
    s = org.unmapped_status
    s.update!(name: "Mystery")
    assert_equal s, org.reload.unmapped_status
    assert_equal 0, org.statuses.where(name: "Unmapped").count
  end

  test "break and lunch lengths default to 15 and 60 minutes and can be changed per organization" do
    org = organizations(:summit)
    assert_equal({ "break" => 15, "lunch" => 60 }, org.block_lengths)
    assert org.update_block_lengths(break_minutes: "10", lunch_minutes: 45)
    assert_equal({ "break" => 10, "lunch" => 45 }, org.reload.block_lengths)
    assert_equal({ "break" => 15, "lunch" => 60 }, organizations(:other).block_lengths)
  end

  test "changing block lengths keeps the other settings, like the API key" do
    org = organizations(:summit)
    key = org.generate_api_key!
    org.update_block_lengths(break_minutes: 20, lunch_minutes: 30)
    assert_equal org, Organization.find_by_api_key(key)
  end

  test "block lengths must be whole minutes from 1 to 240" do
    org = organizations(:summit)
    [ [ 0, 60 ], [ 15, 241 ], [ "x", 60 ], [ nil, 60 ], [ 15, "" ], [ "1.5", 60 ] ].each do |brk, lunch|
      assert_not org.update_block_lengths(break_minutes: brk, lunch_minutes: lunch), [ brk, lunch ].inspect
      assert org.errors.full_messages.any? { |m| m.include?("whole minutes") }
    end
    assert_equal({ "break" => 15, "lunch" => 60 }, org.reload.block_lengths)
    assert org.update_block_lengths(break_minutes: 1, lunch_minutes: 240)
  end

  # --- targets and grace periods ---

  GOOD_TARGETS = { tst_hours: "7.5", cft_percent: "75", late_grace_minutes: "2", early_leave_grace_minutes: "4",
                   absence_after_minutes: "45", out_of_adherence_grace_minutes: "6" }.freeze

  test "targets default to the plan's numbers" do
    t = organizations(:summit).targets
    assert_equal [ 480, 80, 3, 3, 60, 5 ], [ t.tst_minutes, t.cft_percent, t.late_grace_minutes, t.early_leave_grace_minutes, t.absence_after_minutes, t.out_of_adherence_grace_minutes ]
  end

  test "targets can be changed, and only for that organization" do
    org = organizations(:summit)
    assert org.update_targets(GOOD_TARGETS)
    t = org.reload.targets
    assert_equal [ 450, 75, 2, 4, 45, 6 ], [ t.tst_minutes, t.cft_percent, t.late_grace_minutes, t.early_leave_grace_minutes, t.absence_after_minutes, t.out_of_adherence_grace_minutes ]
    assert_equal 480, organizations(:other).targets.tst_minutes
  end

  test "changing targets keeps the other settings, like the API key and break lengths" do
    org = organizations(:summit)
    key = org.generate_api_key!
    org.update_block_lengths(break_minutes: 10, lunch_minutes: 45)
    org.update_targets(GOOD_TARGETS)
    assert_equal org, Organization.find_by_api_key(key)
    assert_equal({ "break" => 10, "lunch" => 45 }, org.reload.block_lengths)
  end

  test "bad targets are refused with a sentence each, and nothing is saved" do
    org = organizations(:summit)
    assert_not org.update_targets(GOOD_TARGETS.merge(tst_hours: "x", cft_percent: "101", absence_after_minutes: "0", late_grace_minutes: "-1", out_of_adherence_grace_minutes: "2.5"))
    assert_equal [ "TST target must be between 0.5 and 24 hours.", "CFT target must be a whole percent from 1 to 100.", "Late login grace must be whole minutes from 0 to 240.",
                   "Absent after must be whole minutes from 1 to 720.", "Out of adherence grace must be whole minutes from 0 to 240." ], org.errors.full_messages
    assert_equal 480, org.reload.targets.tst_minutes
  end

  test "each limit is enforced exactly at its edge" do
    org = organizations(:summit)
    { tst_hours: [ "0.4", "24.1", "-1", "0", "" ], cft_percent: [ "0", "101", "-5", "75.5", "" ], late_grace_minutes: [ "-1", "241", "2.5", "" ],
      early_leave_grace_minutes: [ "-1", "241", "" ], absence_after_minutes: [ "0", "721", "-1", "" ], out_of_adherence_grace_minutes: [ "-1", "241", "" ] }.each do |field, bad_values|
      bad_values.each do |value|
        assert_not org.update_targets(GOOD_TARGETS.merge(field => value)), "#{field}=#{value.inspect} should be refused"
      end
    end
    assert_equal 480, org.reload.targets.tst_minutes
  end

  test "a missing value is refused, and the edges of the ranges are allowed" do
    org = organizations(:summit)
    assert_not org.update_targets(GOOD_TARGETS.except(:cft_percent))
    assert org.update_targets(GOOD_TARGETS.merge(tst_hours: "24", cft_percent: "100", late_grace_minutes: "0", absence_after_minutes: "720"))
    assert org.update_targets(GOOD_TARGETS.merge(tst_hours: "0.5", cft_percent: "1"))
  end

  # --- the company time zone ---

  test "a new company starts on Eastern Time" do
    assert_equal "America/New_York", Organization.new.timezone
    assert_equal "Eastern Time (US & Canada)", Organization.new.time_zone_label
  end

  test "the time zone can be changed to any real zone, and a bad one is refused and leaves it alone" do
    org = organizations(:summit)
    assert org.update_time_zone("Asia/Tokyo")
    assert_equal "Asia/Tokyo", org.reload.timezone
    assert_not org.update_time_zone("Mars/Olympus")
    assert_equal "Asia/Tokyo", org.timezone, "the in-memory value is put back"
    assert_not org.update_time_zone("")
    assert_equal "Asia/Tokyo", org.reload.timezone
    assert_equal "America/New_York", organizations(:other).timezone
  end

  test "the time zone label is the friendly name, falling back to the plain name" do
    assert_equal "Central Time (US & Canada)", organizations(:summit).time_zone_label
    assert_equal "Tokyo", Organization.new(timezone: "Asia/Tokyo").time_zone_label
  end
end
