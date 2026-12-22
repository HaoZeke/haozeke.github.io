# frozen_string_literal: true

# Publishes the search index as two packed files. Hugo names them in the pages when it runs
# with this setting, and the encoder writes them afterwards. "hugo server" has no such step,
# which is why the setting is not in config.toml.

task :usePackedSearchIndex do
  ENV["HUGO_PARAMS_SEARCH_INDEXFORMAT"] = "capnp"
end

Rake::Task[:hugoBuild].enhance([:usePackedSearchIndex]) do
  sh "node", "themes/hello-friend-ng-hz/scripts/encode-site-data.ts", "public"
end
