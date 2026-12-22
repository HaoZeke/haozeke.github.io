# frozen_string_literal: true

# Publishes the search index and the list of repositories with write access as packed files.
# Hugo names them in the pages when it runs with this setting, and the encoder writes them
# afterwards. "hugo server" has no such step, which is why the setting is not in config.toml.

task :usePackedData do
  ENV["HUGO_PARAMS_DATAFORMAT"] = "capnp"
end

Rake::Task[:hugoBuild].enhance([:usePackedData]) do
  sh "node", "themes/hello-friend-ng-hz/scripts/encode-site-data.ts", "public", "data/write-access.json"
end
