# Notifications and status

English · [简体中文](zh-CN/NOTIFICATIONS.md) · [Documentation](README.md)

[User guide](USAGE.md) · [CLI](CLI.md) · [IDs and caller context](CLI-CORE.md) · [Keyboard shortcuts](KEYBINDINGS.md)

**Status tells you where a task stands. A notification asks you to come back to it.** For example, a test script can set a Tab to Waiting and send “Review the test results”. After you read the notification, the Tab still shows Waiting until you or the script change it.

| Aspect | Status | Notification |
| --- | --- | --- |
| Ownership | Each Workspace, Desk and Tab has one optional current value | Each message belongs to one Tab. A Tab can have several messages. |
| Display | Sidebar status icon and the Status view in Activity | Sidebar unread dot, Notifications in Activity and optional macOS banners |
| Retention | Saved with its owner. A restored `running` value does not establish that a process is still running. | Kept in the current Nomoo instance until you quit |

Nomoo leaves progress reporting to you, your scripts and hooks in your existing tools. It never infers progress from terminal output. A child's status leaves its parent's status alone. Clearing a status preserves notifications.

## Try a notification across Desks

Run this in a Nomoo terminal, then press **⇧⌘T** within five seconds to start another Desk. The notification stays inside the app so you can keep typing in the new Desk.

```sh
sleep 5 &&
  nomoo tab set self --status waiting &&
  nomoo --api 2 notify --kind waiting --title "Review the test results" --silent
```

Press **⇧⌘U** to jump to the most recently updated unread Tab whose source is still available. If you have other notifications, press **⇧⌘A** to search by title. The original Tab's unread dot disappears when you return, but the waiting icon remains. Run either command in the original terminal to update or clear the status.

```sh
nomoo tab set self --status running
nomoo tab set self --status ""
```

## Use the sidebar

Click the icon of a Workspace, Desk or Tab to change its status. Right-click a Tab for **Status**, **Send notification…** or **Mark as read**. For the current Tab, **⇧⌘I** opens the status menu and **⌃⌘I** opens the notification composer.

| Status | Sidebar indicator |
| --- | --- |
| `running` | Cyan waveform |
| `waiting` | Orange hourglass |
| `done` | Green checkmark |
| `failed` | Red slashed lightning bolt |
| `warning` | Yellow triangle |
| `idle` | Gray crescent |
| Custom label | Purple tag. Hover to see the original text. |

Idle is an explicit status. Clearing a status restores the content type icon on a standalone Tab row. Custom labels allow up to 40 characters and exclude control characters.

The sidebar keeps each Desk's last focused Tab, Tabs with status and Tabs with unread messages in its list of [Always Visible Tabs](DESIGN.md#4-navigation-selection-and-status). Multiple unread messages in one Tab share a single dot. Collapsed Workspaces and Desks count Tabs with unread messages. When a single always-visible Tab appears inline, its unread dot follows it. The main Tab bar shows only content type, title and selection.

## Activity panel

Click **Activity** at the bottom of the sidebar or press **⇧⌘A** to review notifications and statuses across all windows. Activity opens to Notifications when there are unread messages and to Status otherwise.

Choose **Open in Tab** to bring the current view, search and unread filter into the Desk. Drag the tab beside a terminal to keep the list visible when you jump to a source. Restarting restores the tab without the filter, searches or notifications.

- **Notifications** groups messages by unread, read and unavailable source, most recently updated first within each group. Search by title, body, source or kind. Hover to mark a message as read or remove it. Marking all as read and clearing read messages apply only to the filtered results.
- **Status** groups items by waiting, failed, warning, running, done, idle and custom status. Search by status, name, path or ID. Hover and click the pencil to edit or the minus sign to clear. Editing leaves you in the current window.

| Default shortcut | Action |
| --- | --- |
| Tab, ⌘F | Switch views, focus the search field |
| ↑ / ↓, Return | Select an item, jump to its source. Clicking an item also jumps. |
| ⌘U | Toggle Unread only |
| ⌘R, ⇧⌘R | Mark the selected notification as read, mark the current list as read |
| ⌘I | Edit the selected item's status |
| ⌘⌫, ⇧⌘⌫ | Remove the selected notification or clear the selected status, clear read notifications in the current list |
| Esc, ⌘W | Dismiss the floating panel and restore focus. Use ⌘W to close an Activity tab |

Text editing shortcuts take priority while you edit the search field. During input method composition, Esc cancels composition first. Clicking outside closes the panel immediately and focuses the clicked location. Change bindings under **Settings → Shortcuts** or inspect local bindings with `nomoo keybinding list --scope activity`.

## Navigation and read state

Opening Activity, searching, moving the selection, querying the CLI and dismissing a system banner all preserve unread state. A Tab visible in another pane keeps its dot. A notification for the focused Tab also starts as unread.

- Navigation uses the Tab ID. After a move, the notification follows the Tab's current Workspace and Desk. When a session ID is recorded, Nomoo verifies the original session too.
- A successful jump marks all messages that were unread in the Tab before the jump began as read. Messages arriving during navigation stay unread. Use the checkmark or `notification read` to handle one message.
- After a source closes, is archived or changes session, the old message remains available for review but drops out of the actionable unread count. A jump never reopens a Workspace or redirects to a similarly named Tab. A busy window or a blocked switch leaves the notification unread.

## CLI usage

`notify` defaults to the calling Tab. In an external script, pass a full ID with `--tab`. You can obtain it from **Copy ID** in the context menu. The target must be loaded. A notification identifies the target it refers to and cannot authenticate the sender.

```sh
id=$(nomoo --api 2 notify --tab self --kind done --title "Build complete" \
  --body "The report is ready" --silent --field id) &&
  nomoo notification get "$id" --json
nomoo notification list --workspace self --unread --limit 20 --json
nomoo notification unread --json
```

`--kind` accepts `waiting`, `done` and `failed`. A title is required and limited to 240 characters. The optional body allows up to 1024 UTF-8 bytes. Both fields must fit on one line. In the legacy command `nomoo notify --status done --title "Build complete"`, `--status` refers only to the notification kind.

| Command | Behavior |
| --- | --- |
| `nomoo notification focus "$id"` | Jump to the source of a particular message |
| `nomoo notification focus --next` | Jump to the most recently updated available unread source |
| `nomoo notification read "$id"` | Mark only that message as read without jumping |
| `nomoo notification read --tab self` | Mark messages in the calling Tab as read |
| `nomoo notification clear "$id"` | Remove one message |
| `nomoo notification clear --read` | Clear all read messages regardless of the panel filter |

`list` and `unread` accept `--workspace`, `--tab` and `--kind` filters. The list is sorted by update time, newest first. `--offset` starts at 0. `--limit` defaults to 50 and has a maximum of 100. In JSON, `data.items` contains the current page and `data.total` counts all matches. `unreadNotificationCount` counts unread messages and `unreadTabCount` counts the Tabs they belong to.

A successful send means Nomoo accepted the in-app notification. Use `--json` to retrieve `data.id`, `data.accepted` and `data.systemDelivery`. Query `notification get` to check subsequent changes.

| Field | Meaning |
| --- | --- |
| `id`, `tabId`, `sessionId` | Notification ID, source Tab ID and optional original session ID |
| `workspaceId`, `deskId`, `source` | Ownership and display path that follow the Tab while its source is valid |
| `targetState` | `live` is reachable, `closed` has closed, `sessionChanged` has a different session |
| `createdAt`, `updatedAt`, `repeatCount` | Creation time, latest update and count after merging repeats |
| `readAt`, `unread` | Time marked as read and a flag that is true only for an available, unread source |
| `systemDelivery` | `pending` awaits processing, `submitted` was accepted by macOS, `suppressed` was withheld, `denied` lacks permission, `failed` could not be submitted |

With no available unread notification, `focus --next` returns `NO_UNREAD`. Navigation to a message or original session that is no longer valid returns `TARGET_GONE`.

## macOS banners and privacy

**Settings → General → Notifications** shows authorization status and a **System Settings…** button. Nomoo and Nomoo Dev each request permission the first time they need to deliver a banner. Permission, Focus and alert style can affect visibility. Even if `systemDelivery` is `submitted`, the recipient may never have seen or read the message.

The `notifications` section of [settings.jsonc](CONFIGURATION.md) contains these preferences.

| Key | Default | Effect |
| --- | --- | --- |
| `banners` | `true` | Allow system banner attempts |
| `sound` | `false` | Request the system sound on submission |
| `suppressFocused` | `true` | Suppress banners when Nomoo is in the foreground and the source is focused |
| `privateTitles` | `false` | Show only “New activity in Nomoo” and hide the title and kind |

The body stays in the app and local CLI. Choose **In-app only** or pass `--silent` to skip system delivery. Before submission, Nomoo rechecks whether the message was read or its source became unavailable while permission was pending. The stricter privacy choice at send time or submission time wins. Later preference changes cannot alter banners already submitted to macOS.

## Retries and retention

- Reuse `--request-id` for retries of one request. IDs allow up to 128 characters. An instance remembers the latest 400 request IDs. While the message is valid, the same request returns the original record without increasing the repeat count. Reusing an ID with different content returns `CONFLICT`.
- When the same Tab and session receive identical unread notifications within 10 seconds, Nomoo matches kind, title and body, merges the messages, updates `repeatCount` and reorders the list without submitting another banner.
- Each Tab can attempt one system notification per five seconds. An instance can attempt 20 in 60 seconds. Messages over these limits still appear in the app.
- Each instance retains up to 200 notifications. At capacity, Nomoo removes the oldest read or unavailable message first, then the oldest unread message if all are still actionable. Quitting clears notifications. Workspace snapshots exclude them.
