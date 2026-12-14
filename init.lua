-- Jira for Rex
--
-- Pick one of your Jira issues from the command palette. The issue moves to
-- In Progress and a window opens for it, named after it.
--
--   require("plugins.jira").setup{
--     site    = "your-team.atlassian.net",
--     email   = "you@example.com",
--     dir     = "~/code/app",
--     command = "git switch -c {branch} 2>/dev/null || git switch {branch}",
--   }
--
-- The README lists every option and says where the API token goes.
--
-- Adapted from rex-linear (https://github.com/bedirhangull/rex-linear), MIT.

local M = {}

local SHELL = "com.superlogical.terminal.shell"

-- What `setup` can change. The README describes each one.
local config = {
  site = false,         -- your Jira Cloud site, such as "your-team.atlassian.net"
  email = false,        -- the email of your Atlassian account
  project = false,      -- a project key such as "ENG", or false for every project
  jql = false,          -- a JQL filter in place of the default one
  limit = 50,           -- how many issues to ask for
  start = true,         -- move a picked issue to In Progress
  dir = false,          -- folder the issue's window opens in
  command = false,      -- typed into the window and run
  bind = false,         -- a key for "Jira: Start an Issue"
  key_command = false,  -- a command that prints the API token
  on_pick = false,      -- function(issue, ctx), in place of opening a window
}

local function fail(message)
  error("Jira: " .. message, 0)
end

local function trim(text)
  return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

---------------------------------------------------------------------------
-- Text helpers
---------------------------------------------------------------------------

-- Letters that are not ASCII, spelled with the ASCII letter closest to them,
-- so a branch name can be typed on any keyboard.
local ASCII = {
  ["ç"] = "c", ["Ç"] = "C", ["ğ"] = "g", ["Ğ"] = "G", ["ı"] = "i", ["İ"] = "I",
  ["ö"] = "o", ["Ö"] = "O", ["ş"] = "s", ["Ş"] = "S", ["ü"] = "u", ["Ü"] = "U",
  ["ä"] = "a", ["Ä"] = "A", ["ß"] = "ss", ["é"] = "e", ["è"] = "e", ["ê"] = "e",
  ["á"] = "a", ["à"] = "a", ["â"] = "a", ["í"] = "i", ["ó"] = "o", ["ú"] = "u",
  ["ñ"] = "n", ["Ñ"] = "N", ["å"] = "a", ["Å"] = "A", ["ø"] = "o", ["Ø"] = "O",
}

local BRANCH_MAX = 80

--- A branch name for an issue, as Jira's own "Create branch" spells it:
--- the key, then the title with every run of other characters made one dash.
--- "ENG-12", "Fix the log-in page!" gives "ENG-12-Fix-the-log-in-page".
function M.branch_name(id, title)
  local words = tostring(title or "")
  for from, to in pairs(ASCII) do words = words:gsub(from, to) end
  words = words:gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
  local name = words == "" and id or (id .. "-" .. words)
  if #name > BRANCH_MAX then
    name = name:sub(1, BRANCH_MAX)
    -- Cut at a dash, so no word is left half.
    local last = name:find("%-[^%-]*$")
    if last and last > #id then name = name:sub(1, last - 1) end
    name = name:gsub("%-+$", "")
  end
  return name
end

-- Jira Cloud stores rich text as a tree, the Atlassian Document Format.
-- This writes it out as plain text with a little Markdown: headings, lists,
-- code blocks, quotes and links.
local function adf(node, out, ctx)
  if type(node) ~= "table" then return end
  local t, attrs = node.type, node.attrs or {}

  local function children(c)
    for _, child in ipairs(node.content or {}) do adf(child, out, c or ctx) end
  end
  local function line_start()
    if #out > 0 and out[#out]:sub(-1) ~= "\n" then out[#out + 1] = "\n" end
    out[#out + 1] = ctx.indent
  end

  if t == "text" then
    local text = node.text or ""
    for _, mark in ipairs(node.marks or {}) do
      if mark.type == "code" then text = "`" .. text .. "`" end
      if mark.type == "link" and mark.attrs and mark.attrs.href and mark.attrs.href ~= text then
        text = "[" .. text .. "](" .. mark.attrs.href .. ")"
      end
    end
    out[#out + 1] = text
  elseif t == "hardBreak" then
    out[#out + 1] = "\n" .. ctx.indent
  elseif t == "mention" then
    out[#out + 1] = attrs.text or "@someone"
  elseif t == "emoji" then
    out[#out + 1] = attrs.text or attrs.shortName or ""
  elseif t == "inlineCard" or t == "blockCard" or t == "embedCard" then
    out[#out + 1] = attrs.url or ""
  elseif t == "date" and attrs.timestamp then
    out[#out + 1] = os.date("!%Y-%m-%d", math.floor(tonumber(attrs.timestamp) / 1000))
  elseif t == "status" then
    out[#out + 1] = "[" .. (attrs.text or "") .. "]"
  elseif t == "paragraph" then
    line_start(); children(); out[#out + 1] = "\n"
  elseif t == "heading" then
    line_start(); out[#out + 1] = string.rep("#", attrs.level or 1) .. " "; children(); out[#out + 1] = "\n"
  elseif t == "bulletList" or t == "orderedList" then
    local n = attrs.order or 1
    for _, item in ipairs(node.content or {}) do
      local marker = t == "orderedList" and (n .. ". ") or "- "
      n = n + 1
      line_start(); out[#out + 1] = marker
      local inner = { indent = ctx.indent .. "  ", first = true }
      for i, child in ipairs(item.content or {}) do
        if i == 1 and child.type == "paragraph" then
          for _, c in ipairs(child.content or {}) do adf(c, out, inner) end
          out[#out + 1] = "\n"
        else
          adf(child, out, inner)
        end
      end
    end
  elseif t == "taskList" then
    for _, item in ipairs(node.content or {}) do
      line_start()
      out[#out + 1] = ((item.attrs or {}).state == "DONE") and "- [x] " or "- [ ] "
      for _, c in ipairs(item.content or {}) do adf(c, out, { indent = ctx.indent .. "  " }) end
      out[#out + 1] = "\n"
    end
  elseif t == "codeBlock" then
    line_start(); out[#out + 1] = "```" .. (attrs.language or "") .. "\n"
    for _, child in ipairs(node.content or {}) do out[#out + 1] = child.text or "" end
    out[#out + 1] = "\n" .. ctx.indent .. "```\n"
  elseif t == "blockquote" then
    children({ indent = ctx.indent .. "> " })
  elseif t == "rule" then
    line_start(); out[#out + 1] = "---\n"
  elseif t == "mediaSingle" or t == "mediaGroup" or t == "media" then
    line_start(); out[#out + 1] = "(attachment)\n"
  elseif t == "table" then
    for _, row in ipairs(node.content or {}) do
      local cells = {}
      for _, cell in ipairs(row.content or {}) do
        local parts = {}
        for _, c in ipairs(cell.content or {}) do adf(c, parts, { indent = "" }) end
        cells[#cells + 1] = trim(table.concat(parts):gsub("%s*\n%s*", " "))
      end
      line_start(); out[#out + 1] = "| " .. table.concat(cells, " | ") .. " |\n"
    end
  else
    -- doc, panel, expand, listItem, and whatever Atlassian adds next.
    children()
  end
end

--- The plain text of a field that holds Atlassian Document Format.
function M.text_of(doc)
  if type(doc) == "string" then return trim(doc) end
  if type(doc) ~= "table" then return "" end
  local out = {}
  adf(doc, out, { indent = "" })
  local text = table.concat(out):gsub("[ \t]+\n", "\n"):gsub("\n\n\n+", "\n\n")
  return trim(text)
end

---------------------------------------------------------------------------
-- Talking to Jira
---------------------------------------------------------------------------

local function site_url()
  local site = trim(config.site)
  if site == "" then site = trim(os.getenv("JIRA_SITE")) end
  if site == "" then fail("no site. Set site in setup, such as \"your-team.atlassian.net\".") end
  site = site:gsub("^https?://", ""):gsub("/+$", "")
  if not site:match("^[%w%.%-]+$") then fail("site should look like your-team.atlassian.net, not " .. site) end
  return "https://" .. site
end

local function account_email()
  local email = trim(config.email)
  if email == "" then email = trim(os.getenv("JIRA_EMAIL")) end
  if email == "" then fail("no email. Set email in setup, or JIRA_EMAIL.") end
  return email
end

-- The token is looked for in three places, in this order: the command in
-- `key_command`, the JIRA_API_TOKEN environment variable, and a macOS
-- Keychain item named jira-api-token.
local function find_token()
  if config.key_command then
    local r, err = rex.exec(config.key_command, { timeout = 15 })
    if not r then fail("key_command could not run: " .. tostring(err)) end
    local token = trim(r.stdout)
    if not r.ok or token == "" then
      fail("key_command did not print a token. " .. trim(r.stderr))
    end
    return token
  end

  local token = trim(os.getenv("JIRA_API_TOKEN"))
  if token ~= "" then return token end

  local r = rex.exec({ "/usr/bin/security", "find-generic-password", "-s", "jira-api-token", "-w" }, { timeout = 15 })
  if r and r.ok and trim(r.stdout) ~= "" then return trim(r.stdout) end

  fail("no API token found. The README says where to put it.")
end

-- One action sends several requests, and a password manager can take a
-- second to answer. So the token is held in memory for up to HOLD seconds,
-- which is as long as an action may run. It is never written anywhere.
local HOLD = 30
local held, held_at

local function api_token()
  if held and os.time() - held_at < HOLD then return held end
  held = nil

  local token = find_token()
  -- A token is one line. Anything else would not reach Jira intact.
  if token:find("%c") then fail("the API token has a line break or a control character in it") end
  -- Atlassian tokens are letters, digits and a few symbols, never a space.
  if token:find("%s") then fail("the API token has a space in it, so it is likely not the token. Save it again.") end

  held, held_at = token, os.time()
  return token
end

-- curl's config file syntax: a quoted string with \ and " escaped.
local function curl_quote(text)
  return '"' .. text:gsub('[\\"]', "\\%0") .. '"'
end

-- Jira's own words for why a request failed, when it gave any.
local function jira_message(body)
  local reply = rex.json.decode(body or "")
  if type(reply) ~= "table" then return nil end
  local parts = {}
  for _, m in ipairs(reply.errorMessages or {}) do parts[#parts + 1] = m end
  for field, m in pairs(type(reply.errors) == "table" and reply.errors or {}) do
    parts[#parts + 1] = field .. ": " .. tostring(m)
  end
  if reply.message then parts[#parts + 1] = reply.message end
  if #parts == 0 then return nil end
  return table.concat(parts, " ")
end

-- Sends one request to the REST API and returns the decoded answer, or true
-- for an answer with no body.
local function request(method, path, body)
  local args = {
    "curl", "--silent", "--show-error", "--max-time", "20",
    "--config", "-",
    "--request", method,
    "--header", "Accept: application/json",
    "--write-out", "\n%{http_code}",
  }
  if body ~= nil then
    local data, encode_err = rex.json.encode(body)
    if not data then fail("could not build the request: " .. tostring(encode_err)) end
    args[#args + 1] = "--header"
    args[#args + 1] = "Content-Type: application/json"
    args[#args + 1] = "--data-binary"
    args[#args + 1] = data
  end
  args[#args + 1] = site_url() .. path

  -- curl reads the login from standard input, as a config file. Given as an
  -- argument, the token would show in the machine's process list.
  local user = account_email() .. ":" .. api_token()
  local r, run_err = rex.exec(args, { stdin = "user = " .. curl_quote(user) .. "\n", timeout = 25 })
  if not r then fail("curl could not run: " .. tostring(run_err)) end
  if not r.ok then fail("could not reach Jira. " .. trim(r.stderr)) end

  local text, status = r.stdout:match("^(.*)\n(%d%d%d)$")
  status = tonumber(status)
  if not status then fail("the answer from Jira could not be read") end

  if status == 401 then
    held = nil
    fail("the email and API token were not accepted")
  end
  if status == 403 then fail("your account may not do that. " .. (jira_message(text) or "")) end
  if status == 404 then fail(jira_message(text) or "not found") end
  if status < 200 or status >= 300 then
    fail("Jira answered " .. status .. ". " .. (jira_message(text) or ""))
  end

  if trim(text) == "" then return true end
  local reply = rex.json.decode(text)
  if type(reply) ~= "table" then fail("the answer from Jira was not JSON") end
  return reply
end

local FIELDS = { "summary", "status", "priority", "updated", "project", "issuetype", "description" }

-- An issue as the rest of this file, `command` and `on_pick` see it.
local function issue_from(node)
  local f = node.fields or {}
  local status = f.status or {}
  local id = node.key or ""
  local title = trim((f.summary or ""):gsub("%c", " "))
  return {
    id = id,
    title = title,
    url = site_url() .. "/browse/" .. id,
    branch = M.branch_name(id, title),
    description = M.text_of(f.description),
    priority = (f.priority or {}).name or "",
    type = (f.issuetype or {}).name or "",
    updated = (f.updated or ""):sub(1, 10),
    state = status.name or "",
    state_type = (status.statusCategory or {}).key or "",
    project = (f.project or {}).key or "",
  }
end

local function default_jql()
  local jql = config.jql
  if not jql then
    jql = "assignee = currentUser() AND statusCategory != Done"
    if config.project then jql = jql .. ' AND project = "' .. config.project .. '"' end
  end
  if not jql:lower():find("order%s+by") then jql = jql .. " ORDER BY updated DESC" end
  return jql
end

--- Your issues that match the filter, most recently updated first.
function M.issues()
  local data = request("POST", "/rest/api/3/search/jql", {
    jql = default_jql(),
    maxResults = config.limit,
    fields = FIELDS,
  })
  local list = {}
  for _, node in ipairs(data.issues or {}) do
    list[#list + 1] = issue_from(node)
  end
  -- Jira answers a search with a login it does not accept as if no one had
  -- logged in: no error, and only what anyone may see, often nothing. So an
  -- empty list is checked against who Jira thinks is asking.
  if #list == 0 then request("GET", "/rest/api/3/myself") end
  return list
end

-- An issue key, such as "ENG-123", and nothing that could change the path.
local function check_id(id)
  id = trim(id):upper()
  if not id:match("^[%w_]+%-%d+$") then fail(id .. " is not an issue key such as ENG-123") end
  return id
end

--- One issue, by its key, such as "ENG-123".
function M.issue(id)
  id = check_id(id)
  return issue_from(request("GET", "/rest/api/3/issue/" .. id .. "?fields=" .. table.concat(FIELDS, ",")))
end

--- Moves an issue that has not been started to In Progress: through the
--- transition, of those open to it now, that leads to a status in Jira's
--- "In Progress" category, preferring one named In Progress. An issue that
--- is already started, done or canceled is left alone.
--- Returns the name of the status the issue is in, and whether it moved.
function M.start(id)
  id = check_id(id)
  local now = request("GET", "/rest/api/3/issue/" .. id .. "?fields=status")
  local status = (now.fields or {}).status or {}
  if ((status.statusCategory or {}).key or "") ~= "new" then return status.name or "", false end

  local data = request("GET", "/rest/api/3/issue/" .. id .. "/transitions")
  local pick
  for _, tr in ipairs(data.transitions or {}) do
    local to = tr.to or {}
    if ((to.statusCategory or {}).key) == "indeterminate" then
      local named = (to.name or ""):lower() == "in progress"
      if not pick or (named and not pick.named) then pick = { id = tr.id, name = to.name, named = named } end
    end
  end
  if not pick then fail(id .. " has no transition to an In Progress status") end

  request("POST", "/rest/api/3/issue/" .. id .. "/transitions", { transition = { id = pick.id } })
  return pick.name, true
end

---------------------------------------------------------------------------
-- A window for an issue
---------------------------------------------------------------------------

local function expand(path)
  if path:sub(1, 1) == "~" then return (os.getenv("HOME") or "") .. path:sub(2) end
  return path
end

-- One shell argument, whatever the text contains.
local function quote(text)
  return "'" .. tostring(text):gsub("'", "'\\''") .. "'"
end

local PLACEHOLDERS = { id = true, title = true, branch = true, url = true, description = true }

-- The text to type into the issue's window. In a string, {id}, {title},
-- {branch}, {url} and {description} stand for the issue's values, already
-- quoted for the shell. A function is given the issue and returns the text.
function M.command_for(issue, command)
  if command == nil then command = config.command end
  if type(command) == "function" then
    command = command(issue)
  elseif type(command) == "string" then
    command = command:gsub("{(%a+)}", function(name)
      if PLACEHOLDERS[name] then return quote(issue[name] or "") end
    end)
  end
  if type(command) ~= "string" or command == "" then return nil end
  return (command:gsub("\n*$", "")) .. "\n"
end

--- Opens a window named after the issue, in `dir`, and runs `command` in it.
function M.open(issue, ctx)
  local options = { initial_input = M.command_for(issue) }
  if config.dir then options.cwd = expand(config.dir) end

  local window, err = rex.session.new_window{
    session_id = ctx and ctx.session_id,
    window_label = issue.id,
    layout = rex.layout.block{ flavor = SHELL, options = options },
  }
  if err ~= nil then fail("could not open a window for " .. issue.id .. ". " .. tostring(err)) end
  return window
end

-- Opens a link in the default browser.
local function browse(url)
  if not url:match("^https://") then fail("that issue has no link") end
  for _, opener in ipairs({ "open", "xdg-open" }) do
    local r = rex.exec({ opener, url }, { timeout = 10 })
    if r and r.ok then return end
  end
  fail("could not open " .. url)
end

---------------------------------------------------------------------------
-- The command palette
---------------------------------------------------------------------------

local function second_line(issue)
  local parts = { issue.state }
  if issue.type ~= "" then parts[#parts + 1] = issue.type end
  if issue.priority ~= "" then parts[#parts + 1] = issue.priority end
  if issue.updated ~= "" then parts[#parts + 1] = issue.updated end
  return table.concat(parts, " · ")
end

-- Shows your issues and returns the ones chosen, or nil if you backed out.
local function choose(title, multiple)
  local issues = M.issues()
  if #issues == 0 then
    fail("you have no issues to show" .. (config.project and (" in " .. config.project) or ""))
  end

  local items, by_id = {}, {}
  for _, issue in ipairs(issues) do
    by_id[issue.id] = issue
    items[#items + 1] = {
      id = issue.id,
      title = issue.id .. " · " .. issue.title,
      subtitle = second_line(issue),
      icon = "tag",
    }
  end

  local picked, why = rex.ui.pick{ title = title, placeholder = "Search issues", items = items, multiple = multiple }
  if picked == nil then
    if why and why ~= "cancelled" then fail("the list could not be shown (" .. tostring(why) .. ")") end
    return nil
  end
  if type(picked) ~= "table" then picked = { picked } end

  local chosen = {}
  for _, id in ipairs(picked) do
    if by_id[id] then chosen[#chosen + 1] = by_id[id] end
  end
  -- Confirming with nothing ticked is the same as backing out.
  if #chosen == 0 then return nil end
  return chosen
end

local function define_actions()
  rex.action{
    name        = "jira_start",
    title       = "Jira: Start an Issue",
    description = "Pick from your issues. Each one moves to In Progress and gets its own window.",
    category    = "Jira",
    keywords    = "jira issue ticket task",
    args        = { id = "string?" },
    run         = function(ctx, args)
      local chosen
      if args.id then
        chosen = { M.issue(args.id) }
      else
        chosen = choose("Start a Jira issue", true)
      end
      if not chosen then return end

      local started = {}
      for _, issue in ipairs(chosen) do
        if config.start then issue.state = M.start(issue.id) end
        if config.on_pick then config.on_pick(issue, ctx) else M.open(issue, ctx) end
        started[#started + 1] = issue.id
      end
      return { started = started }
    end,
  }

  rex.action{
    name        = "jira_open",
    title       = "Jira: Open an Issue in the Browser",
    description = "Pick one of your issues and open it on your Jira site.",
    category    = "Jira",
    keywords    = "jira issue ticket browser",
    args        = { id = "string?" },
    run         = function(ctx, args)
      local url, id
      if args.id then
        id = check_id(args.id)
        url = site_url() .. "/browse/" .. id
      else
        local issue = (choose("Open a Jira issue", false) or {})[1]
        if not issue then return end
        id, url = issue.id, issue.url
      end
      browse(url)
      return { opened = id }
    end,
  }
end

function M.setup(opts)
  for name, value in pairs(opts or {}) do
    if config[name] == nil then
      rex.log("warn", "jira: there is no option named " .. tostring(name))
    else
      config[name] = value
    end
  end

  if config.key_command and type(config.key_command) ~= "table" then
    error("jira: key_command must be a list such as { \"pass\", \"show\", \"jira\" }", 0)
  end
  if config.project and not tostring(config.project):match("^[%w_]+$") then
    error("jira: project must be a project key such as \"ENG\"", 0)
  end
  if type(config.limit) ~= "number" or config.limit < 1 or config.limit > 100 then
    error("jira: limit must be a number from 1 to 100", 0)
  end

  define_actions()
  if config.bind then rex.bind(config.bind, "jira_start") end
end

return M
