-- ookcite.lua: Pandoc filter for the references that --citeproc writes.
--
-- Run it after --citeproc, for example
--
--   pandoc --citeproc --lua-filter=ookcite.lua --bibliography=refs.bib in.md
--
-- It gives a [@key] post the same markup as the ookcite org-cite processor
-- (oc-ookcite.el), which is the markup that the OokCite bar on rgoswami.me
-- reads:
--
--   * a citation that citeproc left unlinked (link-citations is false)
--     links to its reference entry, #ref-KEY, when it has one key;
--   * a reference entry <div id="ref-KEY" class="csl-entry"> that has no
--     doi.org link gets one from the DOI of KEY in the bibliography files.
--
-- A post that cites with [cite:@key] and [@key] needs no extra work here.
-- oc-ookcite.el hands the [cite:@key] citations to Pandoc as [@key], so one
-- citeproc run numbers, sorts and disambiguates all of them, and this filter
-- treats the result like any other [@key] post.
--
-- One fallback remains. If reference entries were already rendered into the
-- document before Pandoc ran, the entries are in two lists or twice. The
-- filter then keeps one div#refs, with the first entry of each key. It does
-- not number or sort across the two passes, so the org-cite entries stay
-- first. A document with one list and no repeated entry is not changed.
--
-- Everything else is left alone. A file that cannot be read, or that has no
-- DOI for a key, is skipped without an error.

local List = pandoc.List
local stringify = pandoc.utils.stringify

local dois = {}

local function bibliography_files(meta)
  local files = List()
  local value = meta.bibliography
  if value == nil then
    return files
  end
  if value.t == 'MetaList' then
    for _, item in ipairs(value) do
      files:insert(stringify(item))
    end
  else
    files:insert(stringify(value))
  end
  return files
end

local function read_references(path)
  local handle = io.open(path, 'r')
  if not handle then
    return nil
  end
  local text = handle:read('a')
  handle:close()
  local extension = (path:match('%.(%w+)$') or ''):lower()
  local format
  if extension == 'bib' or extension == 'bibtex' then
    format = 'biblatex'
  elseif extension == 'json' then
    format = 'csljson'
  else
    return nil
  end
  local ok, document = pcall(pandoc.read, text, format)
  if not ok or document.meta.references == nil then
    return nil
  end
  return document.meta.references
end

local function collect_dois(meta)
  for _, path in ipairs(bibliography_files(meta)) do
    local references = read_references(path)
    if references then
      for _, reference in ipairs(references) do
        if reference.id and reference.DOI then
          local id = stringify(reference.id)
          local doi = stringify(reference.DOI)
          if id ~= '' and doi ~= '' then
            dois[id] = doi
          end
        end
      end
    end
  end
end

local function has_link(inlines, needle)
  local found = false
  pandoc.Span(inlines):walk({
    Link = function(link)
      if needle == nil or link.target:lower():find(needle, 1, true) then
        found = true
      end
    end,
  })
  return found
end

local function is_entry(div)
  return div.identifier:sub(1, 4) == 'ref-' and div.classes:includes('csl-entry')
end

local function merge_references(document)
  local lists = {}
  local seen = {}
  local repeated = false
  document:walk({
    Div = function(div)
      if div.identifier == 'refs' then
        lists[#lists + 1] = div
      elseif is_entry(div) then
        repeated = repeated or seen[div.identifier] == true
        seen[div.identifier] = true
      end
    end,
  })
  if #lists == 0 or (#lists == 1 and not repeated) then
    return document
  end

  local content = List()
  local kept = {}
  for index, list in ipairs(lists) do
    for _, block in ipairs(list.content) do
      if block.t == 'Div' and is_entry(block) then
        if not kept[block.identifier] then
          kept[block.identifier] = true
          content:insert(block)
        end
      elseif index == 1 then
        content:insert(block)
      end
    end
  end

  local first = true
  return document:walk({
    Div = function(div)
      if div.identifier ~= 'refs' then
        return nil
      end
      if first then
        first = false
        div.content = content
        return div
      end
      return {}
    end,
  })
end

function Pandoc(document)
  collect_dois(document.meta)
  document = merge_references(document)

  local entries = {}
  document:walk({
    Div = function(div)
      if is_entry(div) then
        entries[div.identifier:sub(5)] = true
      end
    end,
  })

  return document:walk({
    Cite = function(cite)
      if #cite.citations ~= 1 or has_link(cite.content) then
        return nil
      end
      local key = cite.citations[1].id
      if not entries[key] then
        return nil
      end
      local link = pandoc.Link(cite.content, '#ref-' .. key)
      return pandoc.Cite({ link }, cite.citations)
    end,
    Div = function(div)
      if not is_entry(div) then
        return nil
      end
      local doi = dois[div.identifier:sub(5)]
      if not doi then
        return nil
      end
      local blocks = List(div.content)
      local last = blocks[#blocks]
      if not last or (last.t ~= 'Para' and last.t ~= 'Plain') then
        return nil
      end
      if has_link(last.content, 'doi.org/') then
        return nil
      end
      local inlines = List(last.content)
      inlines:insert(pandoc.Space())
      inlines:insert(pandoc.Link('doi:' .. doi, 'https://doi.org/' .. doi))
      blocks[#blocks] = pandoc.Para(inlines)
      div.content = blocks
      return div
    end,
  })
end
