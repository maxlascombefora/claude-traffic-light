# App Prompts: read the desktop app's log, because no hook reports them

A desktop app Session can wait on a prompt that no hook reports. The Light then stays green
while the Session can't continue without me. Seen on 2026-12-15 with Claude Code 2.1.337 under
desktop app 18.57950.0: a Session waited from 11:16:21 to 13:39:53 on the approval for
`mcp__Claude_Browser__preview_start`, and its record stayed `working` the whole time
(`changed_at` equal to the Session start).

## Why the hook does not run

[ADR 0003](./0003-hook-driven-detection.md) enters Blocked on `Notification`
(`permission_prompt`). Checked in the 2.1.337 binary: Claude Code schedules that notification
six seconds after it sends a `can_use_tool` request to the host, and it does so at two of the
six places that send one (the tool permission check and the sandbox network ask). The four
others send the request with no notification.

Observed, twice: the preview server approval ran no `Notification` hook, in a wait of more than
two hours and in one of five minutes. Not confirmed: which of the four places sends that
request. The likely one is the dialog a host tool asks for while it runs, because the app's own
tools raise this prompt after the permission check is over. For the same reason
`PermissionRequest` probably does not cover it; that was not tested.

So no hook is known to report this prompt. The Reporter can't write Blocked for it.

## Decision

The Overlay reads the desktop app's main log (`~/Library/Logs/Claude/main.log`) and keeps the
set of open **App Prompts** per desktop Session id (`host_session_id` on the record):

| Log line                                                              | Effect                          |
|-----------------------------------------------------------------------|---------------------------------|
| `Emitted tool permission request <request> for <tool> in session <id>` | opens an App Prompt             |
| `Received permission response for <request>: ...`                      | closes that App Prompt          |
| `[Stop hook] Query completed for session <id>`                         | closes every one of the Session |
| `Stopping session <id>`                                                | closes every one of the Session |

A Session with an open App Prompt is shown as Blocked, whatever Status its record holds. Its
`changedAt` becomes the time the prompt appeared, so click-to-focus keeps its oldest-first order.
The Overlay applies this in memory. The session files and the Reporter stay as they are.

The log holds every prompt the app shows, also the ones a hook reports six seconds later
(tool permission, `AskUserQuestion`). For those the log turns the Light red six seconds sooner.

## Guards against a stuck red

Of 42 requests in five weeks of logs, 40 have a response line. The two others have none: one
was still open, one belonged to a Session that the app stopped the next day. A prompt with no
response line must not hold the Light red forever, so:

- the end of the turn and the stop of the Session close its prompts (table above);
- a prompt older than the Session's process (`pid_start`) is ignored, because the app started a
  new process for that desktop Session;
- a dead process drops the whole Session (`isLive`, ADR 0003).

## Costs we accept

- The log format is not a contract. When the app changes these lines, App Prompts stop being
  seen and the Light falls back to the hooks: the same behaviour as before this decision, not a
  wrong red. The self-test pins the line shapes we read.
- At launch the Overlay reads the whole log and the one rotated before it (10 MB each), off the
  main thread. After that it reads only the bytes the app added, once per second.
- Terminal Sessions are not affected: they have no `host_session_id`.

## Rejected

- **A `PreToolUse` hook on the tools that prompt.** The hook can't know if the app asks or has a
  stored approval, so it turns red for calls that need nothing from me. ADR 0003 also keeps
  `PreToolUse` out of the tool path.
- **A timeout on Working.** A long tool call and a prompt look the same from the hooks.
