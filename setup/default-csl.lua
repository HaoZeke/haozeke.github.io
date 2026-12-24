-- default-csl.lua: give a Pandoc run the site's default CSL style.
--
-- Run it before --citeproc, as setup/setup-ox-hugo.el arranges for
-- ox-hugo's Pandoc call.
-- That call passes the style file as the metadata field default-csl, from
-- the one setting rg-default-csl-style.
-- A document that names its own style, with csl or citation-style in its
-- metadata (for example csl: apa in the front matter), keeps it.
-- setup/setup-ox-hugo.el rewrites that id to a local file before this
-- filter runs. A value that is not a local file stops the run.
-- Any other document gets the style named by default-csl.

local function local_style(value, label)
  if value == nil then
    return
  end
  local path = pandoc.utils.stringify(value)
  local handle = io.open(path, "r")
  if handle == nil then
    error("rg-csl: " .. label .. " is not a local file: " .. path)
  end
  handle:close()
end

function Meta(meta)
  if meta.csl ~= nil or meta['citation-style'] ~= nil then
    local_style(meta.csl, "csl")
    local_style(meta['citation-style'], "citation-style")
    return nil
  end
  local default = meta['default-csl']
  if default == nil then
    return nil
  end
  local path = pandoc.utils.stringify(default)
  local_style(default, "default-csl")
  meta.csl = pandoc.MetaString(path)
  return meta
end
