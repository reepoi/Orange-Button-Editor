-- Resolves every @code anchor of the review decks the way SlopScoop does, and reports the ones that do not resolve and duplicate slide slugs.
-- Run from the repository root:
--
--   nvim --headless -u NONE -l review/check.lua <path to slopscoop.nvim>
--
-- Symbol anchors (path::name) need the Clojure, Elm, SQL and JavaScript treesitter parsers.

local plugin = assert(arg[1], 'give the path to slopscoop.nvim')
vim.opt.runtimepath:append(plugin)
vim.opt.runtimepath:append(vim.fn.stdpath('data') .. '/site')

local anchor = require('slopscoop.anchor')
local deck = require('slopscoop.deck')
local root = vim.fn.getcwd()
local problems, anchors = 0, 0

for _, file in ipairs(vim.fn.glob('review/*/deck.md', false, true)) do
  local seen = {}
  for _, slide in ipairs(deck.parse(vim.fn.readfile(file))) do
    if seen[slide.slug] then
      print(('%s:%d: duplicate slug %s'):format(file, slide.lnum, slide.slug))
      problems = problems + 1
    end
    seen[slide.slug] = true
    if #slide.anchors == 0 then
      print(('%s:%d: slide %s shows no code'):format(file, slide.lnum, slide.slug))
      problems = problems + 1
    end
    for _, a in ipairs(slide.anchors) do
      anchors = anchors + 1
      local range, err = anchor.resolve(root, a.anchor)
      if not range then
        print(('%s:%d: %s'):format(file, a.lnum, err))
        problems = problems + 1
      end
    end
  end
end

print(('%d anchors, %d problems'):format(anchors, problems))
vim.cmd(problems > 0 and 'cquit 1' or 'quit')
