# frozen_string_literal: true

require "fileutils"
require "json"
require "securerandom"
require "set"
require "time"

module PostPdf
  # Full write-access inventory → public artifact.
  #
  # Public file keeps aggregate metrics (including private *counts*) but
  # never private repository names or details, nor the name of an owner whose
  # repositories are all private. PDF and site JS both read the public
  # artifact only.
  module WriteAccess
    module_function

    FULL_RELATIVE = [
      "data/write-access.full.json",
      ".tmp/write-access.full.json"
    ].freeze

    # Owners that stay off the public list, one "forge:owner" per line. Local, like the inventory.
    UNLISTED_RELATIVE = "data/write-access.unlisted.txt"

    PUBLIC_RELATIVE = "static/data/write-access.json"
    PACKAGES_YAML = "data/packages.yaml"

    REPO_PUBLIC_KEYS = %w[name full_name access url].freeze
    NOTABLE_PUBLIC_KEYS = %w[name full_name access url forge].freeze
    PRIVATE_VISIBILITIES = %w[private internal].freeze

    def private_repo?(repo)
      return true if repo.nil? || !repo.is_a?(Hash)

      val = repo["private"]
      return true if val == true || val.to_s.strip.downcase == "true"

      vis = repo["visibility"].to_s.strip.downcase
      PRIVATE_VISIBILITIES.include?(vis)
    end

    def find_full_path(root)
      FULL_RELATIVE.each do |rel|
        path = File.join(root, rel)
        return path if File.file?(path)
      end
      env = ENV["WRITE_ACCESS_FULL"]
      return env if env && !env.empty? && File.file?(env)

      nil
    end

    def default_public_path(root)
      File.join(root, PUBLIC_RELATIVE)
    end

    def unlisted_owners(root)
      path = File.join(root, UNLISTED_RELATIVE)
      return [] unless File.file?(path)

      File.readlines(path, encoding: "UTF-8", chomp: true).map { |line| line.strip.downcase }
          .reject { |line| line.empty? || line.start_with?("#") }
    end

    def owner_id(forge, owner)
      "#{forge}:#{owner}".downcase
    end

    def owner_ids(inventory)
      Array(inventory["forges"]).flat_map do |forge|
        Array(forge["orgs"]).map { |org| owner_id(forge["id"], org["org"]) }
      end
    end

    # The inventory without some owners. Their repositories are in none of the figures.
    def without_owners(full, owners)
      return full if owners.empty?

      full.merge(
        "notables" => Array(full["notables"]).reject do |n|
          full_name = (n["full_name"] || n["name"]).to_s
          owners.include?(owner_id(n["forge"] || "github", full_name.rpartition("/").first))
        end,
        "forges" => Array(full["forges"]).map do |forge|
          forge.merge("orgs" => Array(forge["orgs"]).reject { |org| owners.include?(owner_id(forge["id"], org["org"])) })
        end
      )
    end

    # Pure transform: full inventory Hash → public inventory Hash.
    def public_payload(full)
      raise ArgumentError, "full inventory must be a Hash" unless full.is_a?(Hash)

      out = {
        "generated" => full["generated"] || Time.now.utc.strftime("%Y-%m-%d"),
        "total" => 0,
        "public_total" => 0,
        "private_total" => 0,
        "org_count" => 0,
        "forge_count" => 0,
        "notables" => public_notables(Array(full["notables"]), private_repo_ids(full)),
        "forges" => []
      }

      Array(full["forges"]).each do |forge|
        f = public_forge(forge)
        next unless f

        out["forges"] << f
        out["total"] += f["total"]
        out["public_total"] += f["public_total"]
        out["private_total"] += f["private_total"]
      end

      out["forge_count"] = out["forges"].size
      out["org_count"] = out["forges"].sum { |f| f["org_count"] }
      assert_public!(out)
      out
    end

    # The inventory marks repository rows as private, but not its notables, so
    # a notable is also checked against the rows.
    def public_notables(notables, hidden)
      notables
        .reject { |n| private_repo?(n) || repo_ids(n).any? { |id| hidden.include?(id) } }
        .map { |n| n.slice(*NOTABLE_PUBLIC_KEYS) }
    end

    def private_repo_ids(full)
      ids = Set.new
      Array(full["forges"]).each do |forge|
        Array(forge["orgs"]).each do |org|
          Array(org["repos"]).each do |repo|
            next unless repo.is_a?(Hash) && private_repo?(repo)

            ids.merge(repo_ids(repo, forge: forge["id"], org: org["org"]))
          end
        end
      end
      ids
    end

    # The names of one repository: its address, and its full name on a forge.
    def repo_ids(repo, forge: repo["forge"], org: nil)
      full_name = repo["full_name"] || [org, repo["name"]].compact.join("/")
      [repo["url"], "#{forge}:#{full_name}"].compact.map { |id| id.strip.downcase.delete_suffix("/") }
    end

    # The figures count every owner. The list has those with a public repository.
    def public_forge(forge)
      owners = Array(forge["orgs"]).filter_map { |org| public_org(org, forge) }
      return nil if owners.empty?

      {
        "id" => forge["id"],
        "name" => forge["name"] || forge["id"],
        "host" => forge["host"],
        "total" => owners.sum { |o| o["count"] },
        "public_total" => owners.sum { |o| o["public_count"] },
        "private_total" => owners.sum { |o| o["private_count"] },
        "org_count" => owners.size,
        "orgs" => owners.reject { |o| o["repos"].empty? }.sort_by { |o| -o["count"] }
      }
    end

    def public_org(org, forge)
      repos = Array(org["repos"])
      public_repos = repos.reject { |r| private_repo?(r) }.map { |r| public_repo(r) }
      private_count = repos.count { |r| private_repo?(r) }
      public_count = public_repos.size
      count = public_count + private_count
      return nil if count.zero?

      public_repos.sort_by! { |r| (r["name"] || "").downcase }
      {
        "org" => org["org"],
        "count" => count,
        "public_count" => public_count,
        "private_count" => private_count,
        "forge" => org["forge"] || forge["id"],
        "host" => org["host"] || forge["host"],
        "url" => org["url"],
        "repos" => public_repos
      }
    end

    def public_repo(repo)
      out = {}
      REPO_PUBLIC_KEYS.each do |k|
        out[k] = repo[k] if repo.key?(k) && !repo[k].nil?
      end
      out
    end

    # Raise if any private or internal entry slipped into the public payload, or
    # an owner that has nothing public in it.
    # Never includes private repository or org names in the error message.
    def assert_public!(payload)
      leaked_repos = 0
      Array(payload["forges"]).each do |forge|
        Array(forge["orgs"]).each do |org|
          Array(org["repos"]).each do |repo|
            leaked_repos += 1 if private_repo?(repo)
          end
        end
      end
      leaked_notables = Array(payload["notables"]).count { |n| private_repo?(n) }
      total_leaked = leaked_repos + leaked_notables
      if total_leaked.positive?
        raise "public write-access payload still contains #{total_leaked} non-public " \
              "entr#{total_leaked == 1 ? 'y' : 'ies'} (#{leaked_repos} repo, #{leaked_notables} notable)"
      end

      owners = Array(payload["forges"]).flat_map { |forge| Array(forge["orgs"]) }
      nothing_public = owners.count { |owner| Array(owner["repos"]).empty? }
      if nothing_public.positive?
        raise "public write-access payload names #{nothing_public} " \
              "owner#{'s' unless nothing_public == 1} without a public repository"
      end

      true
    end

    # Write public JSON. Optionally sync the figures in data/packages.yaml.
    # Says which owners are new on the public list.
    def export!(root:, full_path: nil, public_path: nil, sync_yaml: true)
      root = File.expand_path(root)
      full_path ||= find_full_path(root)
      return { skipped: true, reason: "no full inventory (looked for #{FULL_RELATIVE.join(", ")})" } unless full_path

      public_path ||= default_public_path(root)
      full = JSON.parse(File.read(full_path, encoding: "UTF-8"))
      payload = public_payload(without_owners(full, unlisted_owners(root)))
      before = File.file?(public_path) ? owner_ids(JSON.parse(File.read(public_path, encoding: "UTF-8"))) : []

      atomic_write(public_path, JSON.pretty_generate(payload) + "\n")

      yaml_path = File.join(root, PACKAGES_YAML)
      sync_packages_yaml!(yaml_path, payload) if sync_yaml && File.file?(yaml_path)

      {
        skipped: false,
        full_path: full_path,
        public_path: public_path,
        total: payload["total"],
        public_total: payload["public_total"],
        private_total: payload["private_total"],
        org_count: payload["org_count"],
        forge_count: payload["forge_count"],
        new_owners: owner_ids(payload) - before
      }
    end

    # Update only the upstream totals in packages.yaml, and the date they are of (no full rewrite).
    # Anchors tightly per `- id:` entry so replacements cannot cross into sibling forges.
    def sync_packages_yaml!(yaml_path, payload)
      text = File.read(yaml_path, encoding: "UTF-8")
      return false unless text.match?(/^upstream:[ \t]*\r?\n/m)

      all_matched = true
      text2 = text.sub(/(^upstream:[ \t]*\r?\n)(.*?)(?=^retired:|\z)/m) do
        head = Regexp.last_match(1)
        block = Regexp.last_match(2)

        %w[total org_count forge_count].each do |field|
          replaced = false
          block = block.sub(/^(  #{field}:[ \t]*)\d+/) do
            replaced = true
            "#{Regexp.last_match(1)}#{payload[field]}"
          end
          all_matched = false unless replaced
        end

        dated = false
        block = block.sub(/^(  updated:[ \t]*)[^\s][^\r\n]*/) do
          dated = true
          "#{Regexp.last_match(1)}'#{payload["generated"]}'"
        end
        all_matched = false unless dated

        Array(payload["forges"]).each do |forge|
          fid = Regexp.escape(forge["id"].to_s)
          entry_re = /^(([ ]*)- id:[ \t]*#{fid}[ \t]*\r?\n)((?:\2[ ]{2,}\S[^\n]*(?:\r?\n|\z)|[ \t]*\r?\n)*)/
          entry_matched = false
          block = block.sub(entry_re) do
            entry_matched = true
            entry_header = Regexp.last_match(1)
            entry_body = Regexp.last_match(3)

            %w[total org_count].each do |field|
              field_matched = false
              entry_body = entry_body.sub(/^([ ]+#{field}:[ \t]*)\d+/) do
                field_matched = true
                "#{Regexp.last_match(1)}#{forge[field]}"
              end
              all_matched = false unless field_matched
            end

            entry_header + entry_body
          end
          all_matched = false unless entry_matched
        end

        head + block
      end

      atomic_write(yaml_path, text2) if text2 != text
      all_matched
    end

    def atomic_write(path, content)
      dir = File.dirname(path)
      FileUtils.mkdir_p(dir)
      tmp = File.join(dir, ".#{File.basename(path)}.tmp.#{Process.pid}.#{SecureRandom.hex(6)}")
      File.write(tmp, content)
      File.rename(tmp, path)
    rescue StandardError
      FileUtils.rm_f(tmp) if tmp && File.exist?(tmp)
      raise
    end
  end
end
