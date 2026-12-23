-- Keeps the options of code blocks, such as { title="main.f90" }, in posts that Pandoc converts.
-- Hugo reads the options behind the language. Pandoc drops them, or writes the language in the
-- braces as well, which Hugo does not understand.

local function fence_around(text)
  local fence = "```"
  while text:find(fence, 1, true) do
    fence = fence .. "`"
  end
  return fence
end

function CodeBlock(block)
  local options = {}
  for name, value in pairs(block.attributes) do
    options[#options + 1] = string.format('%s="%s"', name, (value:gsub('"', '\\"')))
  end
  if #options == 0 then
    return nil
  end
  local fence = fence_around(block.text)
  local opening = string.format("%s%s { %s }", fence, block.classes[1] or "", table.concat(options, " "))
  return pandoc.RawBlock("markdown", table.concat({ opening, block.text, fence }, "\n"))
end
