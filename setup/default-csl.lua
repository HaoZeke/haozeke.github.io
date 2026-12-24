-- default-csl.lua: give a Pandoc run the site's default CSL style.
--
-- Run it before --citeproc, as setup/setup-ox-hugo.el arranges for
-- ox-hugo's Pandoc call.
-- That call passes the style file as the metadata field default-csl, from
-- the one setting rg-default-csl-style.
-- A document that names its own style, with csl or citation-style in its
-- metadata (for example the :csl front matter of a post), keeps it.
-- Any other document gets the style named by default-csl.

function Meta(meta)
  if meta.csl ~= nil or meta['citation-style'] ~= nil then
    return nil
  end
  local default = meta['default-csl']
  if default == nil then
    return nil
  end
  meta.csl = pandoc.MetaString(pandoc.utils.stringify(default))
  return meta
end
