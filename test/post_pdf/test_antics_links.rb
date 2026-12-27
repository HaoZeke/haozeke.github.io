# frozen_string_literal: true

require_relative "test_helper"

class TestAnticsLinks < Minitest::Test
  def setup
    @calls = []
    @status = 201
    @public = "https://sh.turtletech.us/Abc123"
    poster = lambda do |url, headers, body|
      @calls << { url: url, headers: headers, body: body }
      [@status, { "id" => "link-1", "public_url" => @public }]
    end
    @minter = PostPdf::AnticsLinks.new(token: "test-key", post: poster, retry_delay: 0)
  end

  def test_rejects_empty_api_token
    assert_raises(ArgumentError) { PostPdf::AnticsLinks.new(token: "") }
    assert_raises(ArgumentError) { PostPdf::AnticsLinks.new(token: "   ") }
  end

  def test_source_id_and_target
    assert_equal "rgoswami-me-pdf:rm2-ss-dark", PostPdf::AnticsLinks.source_id("rm2-ss", "dark")
    assert_equal(
      "https://rgoswami.me/pdf/rm2-ss-dark.pdf",
      PostPdf::AnticsLinks.target_url("rm2-ss", "dark")
    )
  end

  def test_mint_posts_ookcite_shaped_body
    entries = {
      "rm2-ss" => {
        "title" => "reMarkable Screen Sharing",
        "year" => "2024",
        "files" => { "dark" => "rm2-ss-dark.pdf" }
      }
    }
    result = @minter.mint(entries)
    assert_equal 1, @calls.size
    call = @calls.first
    assert_equal "https://antics-api.turtletech.us/api/links", call[:url]
    assert_equal "Bearer test-key", call[:headers]["Authorization"]
    assert_equal "rgoswami.me-post-pdf/1", call[:headers]["User-Agent"]
    assert_equal "rgoswami-me-pdf:rm2-ss-dark", call[:headers]["Idempotency-Key"]
    body = call[:body]
    assert_equal "https://rgoswami.me/pdf/rm2-ss-dark.pdf", body["target_url"]
    assert_equal "rgoswami-me-pdf:rm2-ss-dark", body["source_id"]
    assert_equal 302, body["status_code"]
    assert_equal false, body["forward_query"]
    assert_equal %w[blog pdf dark], body["tags"]
    assert_equal "Blog/pdf/2024", body["folder_path"]
    assert_equal "reMarkable Screen Sharing (dark)", body["title"]
    assert_equal "https://sh.turtletech.us/Abc123", result.table.dig("rm2-ss", "dark")
    assert_equal 1, result.created
    assert_equal 0, result.replayed
    assert_empty result.errors
  end

  def test_replaying_a_renamed_post_keeps_the_same_request
    meta = { "title" => "Old", "year" => "2021", "files" => { "light" => "a-light.pdf" } }
    assert_equal 1, @minter.mint("a" => meta).created
    @status = 200
    meta.merge!("title" => "Revised", "year" => "2026")
    assert_equal 1, @minter.mint("a" => meta).replayed
    assert_equal @calls.first, @calls.last
    assert_equal "Revised", meta["title"]
  end

  def test_year_from_offset_date
    assert_equal "2020", PostPdf::AnticsLinks.year_for("date" => "2020-02-11T23:28:00-06:00")
    assert_equal "2020", PostPdf::AnticsLinks.year_for("year" => "2020")
    assert_nil PostPdf::AnticsLinks.year_for({})
  end

  def test_missing_year_is_an_error
    result = @minter.mint(
      "rm2-ss" => { "title" => "x", "files" => { "dark" => "x" } }
    )
    assert_equal 0, @calls.size
    assert_match(/missing publish year/, result.errors[0]["error"])
  end

  def test_rejects_invalid_slugs_in_mint_and_enrichment
    dir = Dir.mktmpdir("antics-slug")
    begin
      assert_nil PostPdf::AnticsLinks.year_from_content(dir, "../secret")
      assert_nil PostPdf::AnticsLinks.year_from_content(dir, "a/b")

      entries = {
        "../evil" => { "title" => "Evil", "year" => "2024", "files" => { "dark" => "x" } },
        "good-post" => { "title" => "Good", "year" => "2024", "files" => { "dark" => "good-dark.pdf" } }
      }
      result = @minter.mint(entries)
      assert_equal 1, result.errors.size
      assert_match(/invalid slug/, result.errors[0]["error"])
      assert_equal "https://sh.turtletech.us/Abc123", result.table.dig("good-post", "dark")
      refute result.table.key?("../evil")
    ensure
      FileUtils.remove_entry(dir)
    end
  end

  def test_replay_is_200
    @status = 200
    entries = { "rm2-ss" => { "title" => "x", "year" => "2024", "files" => { "light" => "x" } } }
    result = @minter.mint(entries)
    assert_equal 1, result.replayed
    assert_equal 0, result.created
  end

  def test_rejects_non_short_host
    poster = lambda { |_u, _h, _b| [201, { "public_url" => "https://example.com/nope" }] }
    minter = PostPdf::AnticsLinks.new(token: "k", post: poster, retry_delay: 0)
    result = minter.mint("a" => { "title" => "A", "year" => "2024", "files" => { "dark" => "a-dark.pdf" } })
    assert_equal 1, result.errors.size
    assert_match(/unexpected public_url/, result.errors[0]["error"])
  end

  def test_enrich_years_from_front_matter_and_org_variants
    dir = Dir.mktmpdir("antics-year")
    FileUtils.mkdir_p(File.join(dir, "content/posts"))
    File.write(
      File.join(dir, "content/posts/rm2-ss.md"),
      "---\ntitle: x\ndate: 2021-08-17T01:00:00+00:00\n---\n\nbody\n"
    )
    File.write(
      File.join(dir, "content/posts/islr-ch2-ch3.md"),
      "+++\ntitle = \"ISLR\"\ndate = 2020-01-15T05:28:00-06:00\n+++\n\nbody\n"
    )
    File.write(
      File.join(dir, "content/posts/snippets-index.md"),
      "---\ntitle: Snippets\nlastmod: 2026-06-12T21:07:48-05:00\n---\n\nbody\n"
    )
    FileUtils.mkdir_p(File.join(dir, "content-org/solutions/SR2"))
    File.write(
      File.join(dir, "content-org/all-posts.org"),
      <<~ORG
        * DONE Finalizers
        CLOSED: [2026-08-10 Mon 20:14]
        :PROPERTIES:
        :EXPORT_HUGO_SECTION: /posts
        :EXPORT_FILE_NAME: f2py-finalizers-generics
        :END:
        * DONE Prefix Trap
        CLOSED: [2019-01-01 Tue 00:00]
        :PROPERTIES:
        :EXPORT_FILE_NAME: foo-bar
        :END:
        * DONE Exact Foo
        :PROPERTIES:
        :EXPORT_FILE_NAME: foo
        :EXPORT_DATE: 2023-05-01 10:00
        :END:
      ORG
    )
    File.write(
      File.join(dir, "content-org/all-snippets.org"),
      <<~ORG
        ** DONE Nix Attrs
        CLOSED: [2021-05-16 Sun 03:47]
        :PROPERTIES:
        :EXPORT_HUGO_BUNDLE: nix-overwrite-attrs
        :EXPORT_FILE_NAME: index
        :END:
      ORG
    )
    File.write(
      File.join(dir, "content-org/solutions/SR2/sol01.Rorg"),
      <<~ORG
        #+title: SR2
        #+date: 2020-06-07
        #+export_file_name: sr2-ch2-ch3-ch4
      ORG
    )
    entries = {
      "rm2-ss" => { "title" => "x", "files" => { "dark" => "x" } },
      "islr-ch2-ch3" => { "title" => "ISLR", "files" => { "dark" => "x" } },
      "snippets-index" => { "title" => "Snippets", "files" => { "dark" => "x" } },
      "f2py-finalizers-generics" => { "title" => "Finalizers", "files" => { "dark" => "x" } },
      "foo" => { "title" => "Foo", "files" => { "dark" => "x" } },
      "nix-overwrite-attrs" => { "title" => "Nix", "files" => { "dark" => "x" } },
      "sr2-ch2-ch3-ch4" => { "title" => "SR2", "files" => { "dark" => "x" } }
    }
    PostPdf::AnticsLinks.enrich_years!(entries, root: dir)
    assert_equal "2021", entries["rm2-ss"]["year"]
    assert_equal "2020", entries["islr-ch2-ch3"]["year"]
    assert_equal "2026", entries["snippets-index"]["year"]
    assert_equal "2026", entries["f2py-finalizers-generics"]["year"]
    assert_equal "2023", entries["foo"]["year"]
    assert_equal "2021", entries["nix-overwrite-attrs"]["year"]
    assert_equal "2020", entries["sr2-ch2-ch3-ch4"]["year"]
  ensure
    FileUtils.remove_entry(dir)
  end

  def test_stops_after_429
    poster = lambda do |_u, _h, _b|
      [429, { "error" => "rate_limited" }]
    end
    minter = PostPdf::AnticsLinks.new(token: "k", post: poster, retry_delay: 0)
    result = minter.mint(
      "a" => { "title" => "A", "year" => "2024", "files" => { "dark" => "a", "light" => "b" } },
      "b" => { "title" => "B", "year" => "2024", "files" => { "dark" => "c" } }
    )
    assert_equal 1, result.errors.size
    assert_equal 429, result.errors[0]["status"]
    assert_match(/429/, result.errors[0]["error"])
    assert_empty result.table
    assert_empty PostPdf::AnticsLinks.blocking_link_errors(result.errors)
  end

  def test_retries_once_on_transient_5xx_and_network_errors
    attempts = 0
    poster = lambda do |_u, _h, _b|
      attempts += 1
      raise SocketError, "temporary dns failure" if attempts == 1

      [201, { "public_url" => "https://sh.turtletech.us/Recovered1" }]
    end
    minter = PostPdf::AnticsLinks.new(token: "k", post: poster, retry_delay: 0)
    res = minter.mint("a" => { "title" => "A", "year" => "2024", "files" => { "dark" => "a" } })
    assert_equal 2, attempts
    assert_empty res.errors
    assert_equal "https://sh.turtletech.us/Recovered1", res.table.dig("a", "dark")

    attempts5xx = 0
    poster5xx = lambda do |_u, _h, _b|
      attempts5xx += 1
      return [502, { "error" => "bad gateway" }] if attempts5xx == 1

      [200, { "public_url" => "https://sh.turtletech.us/Recovered2" }]
    end
    minter5xx = PostPdf::AnticsLinks.new(token: "k", post: poster5xx, retry_delay: 0)
    res2 = minter5xx.mint("a" => { "title" => "A", "year" => "2024", "files" => { "dark" => "a" } })
    assert_equal 2, attempts5xx
    assert_empty res2.errors
    assert_equal 1, res2.replayed
  end

  def test_an_outage_stops_the_minting_but_not_the_build
    {
      "network error: Timeout::Error: read timed out" => -> { raise Timeout::Error, "read timed out" },
      "POST /api/links 503: " => -> { [503, { "raw" => "x" * 1000 }] }
    }.each do |message, answer|
      calls = 0
      poster = lambda do |_u, _h, _b|
        calls += 1
        answer.call
      end
      result = PostPdf::AnticsLinks.new(token: "k", post: poster, retry_delay: 0).mint(
        "a" => { "title" => "A", "year" => "2024", "files" => { "dark" => "a", "light" => "b" } },
        "b" => { "title" => "B", "year" => "2024", "files" => { "dark" => "c" } }
      )
      assert_equal 2, calls, "one request and its retry"
      assert_equal 1, result.errors.size
      assert_includes result.errors[0]["error"], message
      assert_operator result.errors[0]["error"].length, :<, 300
      assert_empty PostPdf::AnticsLinks.blocking_link_errors(result.errors)
    end
  end

  def test_a_refused_key_fails_the_build
    @status = 401
    result = @minter.mint("a" => { "title" => "A", "year" => "2024", "files" => { "dark" => "a" } })
    assert_equal 401, result.errors[0]["status"]
    assert_equal result.errors, PostPdf::AnticsLinks.blocking_link_errors(result.errors)
  end

  def test_links_of_earlier_builds_survive_an_outage
    entries = { "a" => { "title" => "A", "year" => "2024", "files" => { "dark" => "a" } } }
    @minter.mint(entries)
    @status = 503
    Dir.mktmpdir("antics-outage") do |dir|
      path = File.join(dir, "pdf_links.json")
      @minter.write_result_json!(path, @minter.mint(entries), entries)
      assert_equal({ "a" => { "dark" => @public } }, JSON.parse(File.read(path)))
    end
  end

  def test_write_result_json_preserves_existing_links_on_429_and_errors
    dir = Dir.mktmpdir("antics-preserve")
    path = File.join(dir, "pdf_links.json")
    File.write(
      path,
      JSON.pretty_generate(
        "alpha" => { "light" => "https://sh.turtletech.us/OldA1", "dark" => "https://sh.turtletech.us/OldA2" },
        "beta" => { "light" => "https://sh.turtletech.us/OldB1", "dark" => "https://sh.turtletech.us/OldB2" }
      )
    )

    # Mid-batch 429: alpha/light updated, beta never reached
    partial_calls = 0
    poster = lambda do |_u, _h, _b|
      partial_calls += 1
      return [201, { "public_url" => "https://sh.turtletech.us/NewA1" }] if partial_calls == 1

      [429, { "error" => "rate_limited" }]
    end
    minter = PostPdf::AnticsLinks.new(token: "k", post: poster, retry_delay: 0)
    res = minter.mint(
      "alpha" => { "title" => "Alpha", "year" => "2024", "files" => { "light" => "a1", "dark" => "a2" } },
      "beta" => { "title" => "Beta", "year" => "2024", "files" => { "light" => "b1", "dark" => "b2" } }
    )
    minter.write_result_json!(path, res)
    saved = JSON.parse(File.read(path))
    assert_equal "https://sh.turtletech.us/NewA1", saved.dig("alpha", "light")
    assert_equal "https://sh.turtletech.us/OldA2", saved.dig("alpha", "dark")
    assert_equal "https://sh.turtletech.us/OldB1", saved.dig("beta", "light")
    assert_equal "https://sh.turtletech.us/OldB2", saved.dig("beta", "dark")

    # Immediate 429 with empty result table must leave file intact
    fail_poster = lambda { |_u, _h, _b| [429, { "error" => "rate_limited" }] }
    fail_minter = PostPdf::AnticsLinks.new(token: "k", post: fail_poster, retry_delay: 0)
    fail_res = fail_minter.mint("alpha" => { "title" => "Alpha", "year" => "2024", "files" => { "light" => "a1" } })
    fail_minter.write_result_json!(path, fail_res)
    after_total_fail = JSON.parse(File.read(path))
    assert_equal saved, after_total_fail
  ensure
    FileUtils.remove_entry(dir)
  end

  def test_restores_known_links_per_theme_without_minting
    Dir.mktmpdir("antics-index") do |dir|
      path = File.join(dir, "data", "pdf_links.json")
      saved = "https://sh.turtletech.us/Last-Dark"
      @minter.write_json!(path, "a" => { "dark" => saved, "light" => saved }, "b" => { "light" => saved })
      link = { "title" => "Original title", "urls" => { "light" => @public } }
      entries = { "a" => { "title" => "Revised title", "files" => { "light" => "a-light.pdf" }, "short_link" => link } }
      before = JSON.generate(entries)
      assert_equal 1, PostPdf::AnticsLinks.restore_known!(path, entries)
      assert_equal({ "a" => { "dark" => saved, "light" => @public }, "b" => { "light" => saved } }, JSON.parse(File.read(path)))
      assert_equal before, JSON.generate(entries)
      assert_empty @calls
    end
  end

  def test_an_offline_build_can_start_with_only_the_restored_index
    Dir.mktmpdir("antics-start") do |dir|
      path = File.join(dir, "data", "pdf_links.json")
      link = { "urls" => { "dark" => @public } }
      entries = { "a" => { "files" => { "dark" => "a-dark.pdf" }, "short_link" => link } }
      assert_equal 1, PostPdf::AnticsLinks.restore_known!(path, entries)
      assert_equal({ "a" => { "dark" => @public } }, JSON.parse(File.read(path)))
      assert_empty @calls
    end
  end

  def test_does_not_restore_a_different_file_an_unknown_theme_or_an_invalid_link
    Dir.mktmpdir("antics-invalid") do |dir|
      path = File.join(dir, "pdf_links.json")
      files = { "light" => "a-light.pdf", "dark" => "b-dark.pdf", "other" => "a-other.pdf" }
      urls = { "dark" => @public, "other" => @public }
      entries = {
        "a" => { "files" => files, "short_link" => { "urls" => urls } },
        "../x" => { "files" => { "light" => "../x-light.pdf" }, "short_link" => { "urls" => { "light" => @public } } },
        "b" => { "files" => files, "short_link" => { "urls" => [] } },
        "c" => nil
      }
      [nil, 2, "https://example.com/s", "#{@public}?id=2", "#{@public}/extra", "#{@public}#x", "#{@public}\n"].each do |url|
        urls["light"] = url
        assert_equal 0, PostPdf::AnticsLinks.restore_known!(path, entries)
        refute File.exist?(path)
      end
      assert_empty @calls
    end
  end

  def test_mint_rejects_a_short_url_with_a_query
    @public += "?q=1"
    result = @minter.mint("a" => { "year" => "2024", "files" => { "dark" => "a-dark.pdf" } })
    assert_empty result.table
    assert_match(/unexpected public_url/, result.errors.fetch(0).fetch("error"))
  end

  def test_write_json
    dir = Dir.mktmpdir("antics-links")
    path = File.join(dir, "pdf-links.json")
    @minter.write_json!(path, "rm2-ss" => { "dark" => "https://sh.turtletech.us/Abc123" })
    data = JSON.parse(File.read(path))
    assert_equal "https://sh.turtletech.us/Abc123", data.dig("rm2-ss", "dark")
  ensure
    FileUtils.remove_entry(dir)
  end
end
