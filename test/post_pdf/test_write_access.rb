# frozen_string_literal: true

require_relative "test_helper"

class TestWriteAccess < Minitest::Test
  def full_sample
    {
      "generated" => "2026-07-09",
      "notables" => [
        { "name" => "numpy/numpy", "forge" => "github", "access" => "write", "private" => false },
        { "name" => "HaoZeke/secret", "forge" => "github", "access" => "admin", "private" => true },
        { "name" => "corp/internal-tool", "forge" => "gitlab", "access" => "write", "private" => false, "visibility" => "internal" }
      ],
      "forges" => [
        {
          "id" => "github",
          "name" => "GitHub",
          "host" => "github.com",
          "orgs" => [
            {
              "org" => "HaoZeke",
              "url" => "https://github.com/HaoZeke",
              "repos" => [
                { "name" => "anneal", "access" => "admin", "private" => false, "url" => "https://github.com/HaoZeke/anneal" },
                { "name" => "ST_secret", "access" => "admin", "private" => true },
                { "name" => ".password-store", "access" => "admin", "private" => true },
                { "name" => "corp_internal", "access" => "write", "private" => false, "visibility" => "internal" },
                { "name" => "vis_private", "access" => "write", "visibility" => "private" }
              ]
            },
            {
              "org" => "only-private",
              "repos" => [
                { "name" => "hidden", "access" => "admin", "private" => true }
              ]
            }
          ]
        }
      ]
    }
  end

  def test_public_payload_keeps_aggregate_private_counts
    pub = PostPdf::WriteAccess.public_payload(full_sample)
    assert_equal 6, pub["total"]
    assert_equal 1, pub["public_total"]
    assert_equal 5, pub["private_total"]
    assert_equal 2, pub["org_count"]
    assert_equal 1, pub["forge_count"]

    names = pub["forges"].flat_map { |f| f["orgs"].flat_map { |o| o["repos"].map { |r| r["name"] } } }
    assert_equal ["anneal"], names
    refute_includes names, "ST_secret"
    refute_includes names, ".password-store"
    refute_includes names, "corp_internal"
    refute_includes names, "vis_private"
    refute_includes names, "hidden"

    hz = pub["forges"][0]["orgs"].find { |o| o["org"] == "HaoZeke" }
    assert_equal 5, hz["count"]
    assert_equal 1, hz["public_count"]
    assert_equal 4, hz["private_count"]

    notable_names = pub["notables"].map { |n| n["name"] }
    assert_equal ["numpy/numpy"], notable_names
  end

  def test_an_owner_without_public_repositories_is_counted_but_not_named
    full = full_sample
    full["forges"] << {
      "id" => "gitlab",
      "orgs" => [{ "org" => "also-private", "repos" => [{ "name" => "hidden", "private" => true }] }]
    }

    pub = PostPdf::WriteAccess.public_payload(full)
    refute_match(/only-private|also-private/, JSON.generate(pub))
    assert_equal [7, 1, 6, 3], pub.values_at("total", "public_total", "private_total", "org_count")
    assert_equal [["HaoZeke"], []], pub["forges"].map { |f| f["orgs"].map { |o| o["org"] } }
    assert_equal [[6, 1, 5, 2], [1, 0, 1, 1]],
                 pub["forges"].map { |f| f.values_at("total", "public_total", "private_total", "org_count") }
  end

  def test_notables_follow_the_visibility_of_their_repository
    full = full_sample
    full["notables"] = [
      { "name" => "HaoZeke/anneal", "forge" => "github", "url" => "https://github.com/HaoZeke/anneal" },
      { "name" => "haozeke/st_secret", "forge" => "github" },
      { "name" => "HaoZeke/moved", "forge" => "github", "url" => "https://github.com/HaoZeke/Hidden/" },
      { "name" => "HaoZeke/ST_secret", "forge" => "gitlab", "url" => "https://gitlab.com/HaoZeke/ST_secret" }
    ]
    full["forges"][0]["orgs"][0]["repos"] << {
      "name" => "hidden", "full_name" => "HaoZeke/hidden", "private" => true, "url" => "https://github.com/HaoZeke/hidden"
    }

    notables = PostPdf::WriteAccess.public_payload(full)["notables"]
    assert_equal [%w[github HaoZeke/anneal], %w[gitlab HaoZeke/ST_secret]], notables.map { |n| [n["forge"], n["name"]] }
  end

  def test_an_unlisted_owner_is_in_neither_the_list_nor_the_figures
    full = full_sample
    full["forges"][0]["orgs"] << {
      "org" => "Quiet",
      "repos" => [{ "name" => "open", "private" => false }, { "name" => "closed", "private" => true }]
    }
    full["notables"] << { "name" => "Quiet/open", "forge" => "github" }
    listed = PostPdf::WriteAccess.public_payload(full)
    assert_equal [8, 2, 6, 3], listed.values_at("total", "public_total", "private_total", "org_count")

    kept = PostPdf::WriteAccess.without_owners(full, ["github:quiet"])
    assert_equal PostPdf::WriteAccess.public_payload(full_sample), PostPdf::WriteAccess.public_payload(kept)
  end

  def test_assert_public_checks_notables_and_does_not_leak_private_names
    leaked_repo = {
      "notables" => [],
      "forges" => [
        {
          "id" => "github",
          "orgs" => [
            {
              "org" => "SecretOrg",
              "repos" => [{ "name" => "UltraSecretRepo", "private" => true }]
            }
          ]
        }
      ]
    }
    err1 = assert_raises(RuntimeError) { PostPdf::WriteAccess.assert_public!(leaked_repo) }
    refute_includes err1.message, "SecretOrg"
    refute_includes err1.message, "UltraSecretRepo"
    assert_match(/1 non-public entry/, err1.message)

    leaked_notable = {
      "notables" => [{ "name" => "SecretOrg/InternalNotable", "visibility" => "internal" }],
      "forges" => []
    }
    err2 = assert_raises(RuntimeError) { PostPdf::WriteAccess.assert_public!(leaked_notable) }
    refute_includes err2.message, "SecretOrg"
    refute_includes err2.message, "InternalNotable"
    assert_match(/1 notable/, err2.message)

    leaked_owner = {
      "notables" => [],
      "forges" => [{ "id" => "github", "orgs" => [{ "org" => "SecretOrg", "count" => 2, "repos" => [] }] }]
    }
    err3 = assert_raises(RuntimeError) { PostPdf::WriteAccess.assert_public!(leaked_owner) }
    refute_includes err3.message, "SecretOrg"
    assert_match(/1 owner without a public repository/, err3.message)
  end

  def test_sync_packages_yaml_does_not_cross_forge_boundaries
    dir = Dir.mktmpdir("wa-yaml")
    begin
      yaml_path = File.join(dir, "packages.yaml")
      File.write(yaml_path, <<~YAML)
        upstream:
          title: Write access
          total: 10
          org_count: 2
          forge_count: 2
          forge_summary:
          - id: github
            name: GitHub
            host: github.com
          - id: gitlab
            name: GitLab
            host: gitlab.com
            total: 99
            org_count: 7
        retired:
          title: Retired
      YAML

      payload = {
        "total" => 25,
        "org_count" => 5,
        "forge_count" => 2,
        "forges" => [
          { "id" => "github", "total" => 15, "org_count" => 3 },
          { "id" => "gitlab", "total" => 10, "org_count" => 2 }
        ]
      }

      matched = PostPdf::WriteAccess.sync_packages_yaml!(yaml_path, payload)
      refute matched, "should report false when github entry lacks total/org_count"

      updated = File.read(yaml_path)
      assert_match(/^  total: 25$/, updated)
      # gitlab must receive gitlab's own counts (10, 2), never github's (15, 3)
      gitlab_section = updated[/  - id: gitlab.*?(?=^retired:)/m]
      assert_match(/    total: 10$/, gitlab_section)
      assert_match(/    org_count: 2$/, gitlab_section)
      refute_match(/    total: 15$/, gitlab_section)
    ensure
      FileUtils.remove_entry(dir)
    end
  end

  def test_export_writes_public_json
    root = Dir.mktmpdir("wa-export")
    begin
      full = File.join(root, "data/write-access.full.json")
      FileUtils.mkdir_p(File.dirname(full))
      File.write(full, JSON.generate(full_sample))
      FileUtils.mkdir_p(File.join(root, "static/data"))
      File.write(File.join(root, "data/packages.yaml"), <<~YAML)
        updated: '2026-08-01'
        upstream:
          title: Write access
          updated: '2020-01-01'
          total: 0
          org_count: 0
          forge_count: 0
          forge_summary:
          - id: github
            name: GitHub
            host: github.com
            total: 0
            org_count: 0
        retired:
          title: Retired
      YAML

      result = PostPdf::WriteAccess.export!(root: root)
      refute result[:skipped]
      assert_equal 6, result[:total]
      assert_equal 1, result[:public_total]
      assert_equal 5, result[:private_total]

      pub = JSON.parse(File.read(File.join(root, "static/data/write-access.json")))
      assert_equal 6, pub["total"]
      assert_equal 1, pub["public_total"]
      text = File.read(File.join(root, "static/data/write-access.json"))
      refute_includes text, "ST_secret"
      refute_includes text, "password-store"
      refute_includes text, "corp_internal"
      refute_includes text, "internal-tool"
      refute_includes text, "only-private"

      yaml = File.read(File.join(root, "data/packages.yaml"))
      assert_match(/total: 6/, yaml)
      assert_match(/^  updated: '2026-07-09'$/, yaml)
      assert_match(/^updated: '2026-08-01'$/, yaml, "the date of the versions is not the date of these figures")
    ensure
      FileUtils.remove_entry(root)
    end
  end

  def test_export_keeps_unlisted_owners_out_and_says_who_is_new
    Dir.mktmpdir("wa-unlisted") do |root|
      full = full_sample
      %w[Quiet Loud].each do |owner|
        full["forges"][0]["orgs"] << { "org" => owner, "repos" => [{ "name" => "open", "private" => false }] }
      end
      unlisted = File.join(root, "data/write-access.unlisted.txt")
      FileUtils.mkdir_p(File.dirname(unlisted))
      File.write(File.join(root, "data/write-access.full.json"), JSON.generate(full))
      File.write(unlisted, "# stays off\n\nGitHub:quiet\n")

      result = PostPdf::WriteAccess.export!(root: root)
      assert_equal %w[github:haozeke github:loud], result[:new_owners].sort
      assert_equal 7, result[:total]
      refute_match(/quiet/i, File.read(result[:public_path]))

      File.delete(unlisted)
      assert_equal ["github:quiet"], PostPdf::WriteAccess.export!(root: root)[:new_owners]
    end
  end

  def test_export_skips_without_full
    root = Dir.mktmpdir("wa-skip")
    begin
      result = PostPdf::WriteAccess.export!(root: root)
      assert result[:skipped]
    ensure
      FileUtils.remove_entry(root)
    end
  end
end
