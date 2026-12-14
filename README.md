# Jira for Rex

Pick one of your [Jira](https://www.atlassian.com/software/jira) issues from the [Rex](https://www.superlogical.com/rex) command palette. The issue moves to In Progress and a window opens for it, named after it.

It adds two actions:

| In the command palette | Action | What it does |
| --- | --- | --- |
| Jira: Start an Issue | `jira_start` | Lists the issues assigned to you that are not done. Tick one or several. Each one moves to In Progress and gets its own window. |
| Jira: Open an Issue in the Browser | `jira_open` | Lists the same issues and opens the one you pick on your Jira site. |

Both take an issue's key, so they also work from a terminal or a script without the list:

```sh
rex do jira_start id=ENG-123
rex do jira_open id=ENG-123
```

## Install

```sh
git clone https://github.com/herenereh/rex-jira ~/.config/rex/plugins/jira
```

Add this to `~/.config/rex/init.lua`:

```lua
require("plugins.jira").setup{
  site  = "your-team.atlassian.net",
  email = "you@example.com",
}
```

Then reload:

```sh
rex config reload
```

It needs `curl`, a Jira Cloud site, and an API token for your Atlassian account.

## Site, email and API token

Jira Cloud gives every team its own address, so the plugin has to be told yours: it is the start of any Jira link you have, such as `your-team.atlassian.net`. Jira's API also takes an API token only together with the email of the account it belongs to. Set both in `setup`, or in the `JIRA_SITE` and `JIRA_EMAIL` environment variables.

Create the token at [id.atlassian.com](https://id.atlassian.com/manage-profile/security/api-tokens), under Security, API tokens. Do not put it in `init.lua`. The plugin looks for it in three places, in this order:

1. **A command you name.** Anything that prints the token works, which covers most password managers:

   ```lua
   require("plugins.jira").setup{
     site = "your-team.atlassian.net",
     email = "you@example.com",
     key_command = { "op", "read", "op://Private/Jira/api token" },
   }
   ```

2. **The `JIRA_API_TOKEN` environment variable**, if it is set where Rex starts. A variable set only in your shell's profile may not reach Rex.

3. **The macOS Keychain**, in an item named `jira-api-token`. This command creates it and asks for the token, so the token stays out of your shell history:

   ```sh
   security add-generic-password -a "$USER" -s jira-api-token -w
   ```

The token is read when an action needs it, held in memory for at most 30 seconds, and never written anywhere. It is given to `curl` on standard input, so it is never part of a command line, where other programs on the machine could read it.

## Options

Every option but `site` and `email` is optional.

| Option | Default | What it does |
| --- | --- | --- |
| `site` | `JIRA_SITE` | Your Jira Cloud site, such as `"your-team.atlassian.net"`. |
| `email` | `JIRA_EMAIL` | The email of the Atlassian account the token belongs to. |
| `project` | every project | Only list one project's issues, by its key, such as `"ENG"`. |
| `jql` | see below | Which issues to list, as a JQL query, in place of the default. `project` is ignored when it is set. |
| `limit` | `50` | How many issues to list at most, up to 100. The most recently updated come first. |
| `start` | `true` | Move a picked issue to In Progress. More exactly: an issue in the To Do category moves through the transition that leads to a status in the In Progress category, preferring one named In Progress. One that is already started or done is left alone. `false` changes nothing in Jira. |
| `dir` | Rex's own | The folder the issue's window opens in. `~` works. |
| `command` | none | Text typed into the new window and run. See below. |
| `bind` | none | A key for Jira: Start an Issue, such as `"cmd+shift+j"`. |
| `key_command` | none | A command that prints the API token, as a list. |
| `on_pick` | none | A function called with each picked issue, in place of opening a window. See below. |

The default query is `assignee = currentUser() AND statusCategory != Done`, with `AND project = "ENG"` when `project` is set. A query without `ORDER BY` gets `ORDER BY updated DESC`. To list the issues of the current sprint only:

```lua
jql = "assignee = currentUser() AND sprint in openSprints() AND statusCategory != Done",
```

### A command for each issue

In `command`, `{id}`, `{title}`, `{branch}`, `{url}` and `{description}` stand for the issue's values. Each one arrives quoted for the shell as a single word, so a title with spaces, quotes or `$` in it is safe.

`{branch}` is the name Jira's own "Create branch" gives: the key, then the title with each run of other characters made one dash, such as `ENG-123-Fix-the-log-in-page`. Letters such as ç, ş or ü become c, s and u, and a long name is cut at a word, at most 80 characters.

`{description}` is the issue's description as plain text, with headings, lists, code blocks and links written in Markdown.

Check out the issue's branch, creating it the first time:

```lua
require("plugins.jira").setup{
  site    = "your-team.atlassian.net",
  email   = "you@example.com",
  dir     = "~/code/app",
  command = "git switch -c {branch} 2>/dev/null || git switch {branch}",
}
```

Hand the issue to a coding agent. A placeholder set right against other quoted text makes one argument:

```lua
require("plugins.jira").setup{
  site    = "your-team.atlassian.net",
  email   = "you@example.com",
  dir     = "~/code/app",
  command = "claude 'Work on Jira issue '{id}': '{title}",
}
```

`command` can also be a function that takes the issue and returns the text. Nothing is quoted for you then.

### Doing something else with a picked issue

`on_pick` replaces the window. It gets the issue and the action's context:

```lua
local jira = require("plugins.jira")

jira.setup{
  site = "your-team.atlassian.net",
  email = "you@example.com",
  on_pick = function(issue, ctx)
    rex.log("info", "starting " .. issue.id .. " on " .. issue.branch)
    jira.open(issue, ctx)   -- what the plugin does when there is no on_pick
  end,
}
```

An issue is a table with `id`, `title`, `url`, `branch`, `description`, `state`, `state_type` (`new`, `indeterminate` or `done`), `type`, `priority`, `project` and `updated` (a date, `2026-12-09`).

The module also gives you what the actions are built from: `jira.issues()`, `jira.issue(id)`, `jira.start(id)`, `jira.open(issue, ctx)`, `jira.branch_name(id, title)` and `jira.text_of(adf)`.

## What it reads, writes and runs

- It sends requests to your Jira site with your email and token. It reads the issues the query finds. With `start` on, it changes the status of an issue you picked. It writes nothing else to Jira.
- It runs `curl`, the `key_command` you gave it, `security` to read the Keychain item on a Mac, and `open` or `xdg-open` for a link.
- It types `command` into the window it opens.

These run on the machine your configuration file is on.

## Where it works

Tested with Rex 1.0.1 on macOS and Jira Cloud. Jira Data Center and Server use another login and are not supported. Nothing in it is specific to the Mac except the Keychain lookup, so Linux should work with `key_command` or `JIRA_API_TOKEN`, but that has not been tried.

## License

MIT. Adapted from [rex-linear](https://github.com/bedirhangull/rex-linear). This is a community plugin. It is not made or endorsed by Atlassian or by Superlogical.
