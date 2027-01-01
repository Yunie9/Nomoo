# Nomoo interface design guidelines

English · [简体中文](zh-CN/DESIGN.md) · [Documentation](README.md)

This guide is for contributors working on the interface. Before adding a window, Tab or control, choose an existing component that fits the user's task. Then review [interaction and accessibility](#5-interaction-and-accessibility) and the [checklist for new views](#6-checklist-for-new-views). For everyday use, see the [user guide](USAGE.md).

## 1. Choose a view and component

| User task | Presentation | Preferred implementation |
|---|---|---|
| Work in a terminal, read or edit a file | A Tab on a Desk that users can move or arrange in split panes | [WorkspaceWindow](../Sources/WorkspaceWindow.swift), [DocumentPane](../Sources/DocumentPane.swift) |
| Find text in a terminal | A search bar in the current terminal, wrapping to two rows in narrow panes | [TerminalSearch](../Sources/TerminalSearch.swift) |
| Browse folders, open files quickly or find recent files | One Files panel with shared search, selection and file details | [FileToolsController](../Sources/FileToolsController.swift), [FileSearch](../Sources/FileSearch.swift) |
| Choose and run a command | A command palette attached to the current window | [QuickNavigation](../Sources/QuickNavigation.swift) |
| Handle notifications and statuses | An auxiliary window opened on demand with a native title bar and close button. ⌘W or Esc closes it and restores focus. Jumping to an item focuses the target | [ActivityPanel](../Sources/ActivityPanel.swift) |
| Manage settings or Workspace history, or read the user guide | An auxiliary window | [AppearanceSettings](../Sources/AppearanceSettings.swift), [WorkspaceHistoryWindow](../Sources/WorkspaceHistoryWindow.swift), [ApplicationHelp](../Sources/ApplicationHelp.swift) |
| Enter a short value, confirm an action or review an error | Prefer a sheet attached to the owning window | [NomooAlert](../Sources/WindowGlass.swift), with `NomooAlert.reporting` for errors |
| Choose a file, folder, color or target app | A macOS system picker | Preserve system materials, keyboard behavior and permission prompts |

Files and Activity open in auxiliary windows by default. **Open in Tab** reuses their content in a regular Tab with the same layout, focus and close rules as other Tabs. Clicking outside or following a result leaves the Tab open.

Activity, Workspace History and Files are nonmodal. Clicking outside dismisses the window and passes the click through to its target. Leave focus at the click destination. Child windows and confirmation sheets do not trigger dismissal. Unsaved edits still require confirmation. Closing with Esc or ⌘W restores the original focus.

[WindowGlass.swift](../Sources/WindowGlass.swift) controls backgrounds and list selection styles. [WorkspaceSidebar.swift](../Sources/WorkspaceSidebar.swift) manages sidebar items, and [WorkspaceChrome.swift](../Sources/WorkspaceChrome.swift) provides status indicators and hover effects. [PaneViews.swift](../Sources/PaneViews.swift) handles split panes, Tab titles and drag and drop. [WorkspaceWindow.swift](../Sources/WorkspaceWindow.swift) coordinates window interactions and state. Appearance values come from [GlassPreferences](../Sources/AppearanceSettings.swift) and the global content style. Use the values below to check the implementation. Reuse components in new views and extend the relevant component when a shared capability is missing.

## 2. Windows and glass effects

- **Settings → Appearance** controls the color scheme throughout the app. In [`settings.jsonc`](CONFIGURATION.md#data-locations), `appearance.colorMode` accepts `dark` (Dark, the default), `light` (Light) and `system` (Follow System). Main and auxiliary windows, terminals, Monaco, Markdown and HTML previews should update together.
- When macOS **Reduce Transparency** or **Increase Contrast** is on, use opaque backgrounds and disable wallpaper, blur and tint. Handle this centrally in `WindowGlass.display` and preserve the user's glass settings. Use semantic colors for text, icons and selection so they work on both light and dark backgrounds.
- Give each window one continuous background covering the title bar, corners and content. Use the existing `WindowGlass` in `WorkspaceContentView` for the main window. In auxiliary windows, call `WindowGlass.install(in:)` once after setting the final `contentView`. Keep the background in place when refreshing a list or replacing the content of a view.
- For custom-drawn windows, use `.fullSizeContentView` with a transparent title bar and no extra separator. Fill the bounds with the background and align regular content to `safeAreaLayoutGuide`. Only tool areas designed to merge with the top bar may extend into the title bar. Keep the window controls clear. Dragging blank space across the top of the main window moves it, including gaps in the top tab strips. Dragging Tabs changes the layout. Hiding the sidebar hides its buttons and hover target while keeping the title bar draggable. Single and split Tab strips leave room only for the window controls.
- Settings previews and configuration reloads must update window opacity, window blur, background image, image opacity, image blur and tint together. Window opacity and blur work independently even without a background image. Avoid per-view themes, hard-coded wallpaper, solid overlays covering the whole view and separate blur effects for each row or Tab.
- By default, let the shared background show through tables, scroll views, text containers and WebViews. Use fine separators, spacing and subtle highlights to distinguish levels. System text fields, buttons and native focus rings can keep their own materials. Respect system accessibility preferences and prioritize contrast and visible keyboard focus.
- Create windows on demand and reuse decoded background images. Release temporary views, search tasks and observers on close. Status updates must never create terminals or WebViews. Color changes must preserve sessions and scroll positions.

### Example of a new auxiliary window

Run this code on `MainActor`. The owning controller retains the window. Place a regular list or form inside `body`. Leave `NSAlert` and system pickers to AppKit.

```swift
let panel = AuxiliaryWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 360),
                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
panel.isReleasedWhenClosed = false
panel.title = localized("Workspace History")
WindowGlass.install(in: panel)
guard let content = panel.contentView else { return }
let body = NSView()
body.translatesAutoresizingMaskIntoConstraints = false
content.addSubview(body)
let safe = content.safeAreaLayoutGuide
NSLayoutConstraint.activate([
    body.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
    body.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
    body.topAnchor.constraint(equalTo: safe.topAnchor),
    body.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
])
panel.present(from: NSApp.keyWindow)
```

## 3. Visual hierarchy

Dimensions are in macOS logical points. Prefer the intrinsic sizes of system controls. Allow for window resizing, differences in English and Chinese text length and Retina displays.

| Element | Baseline |
|---|---|
| Window outline | Use continuous corners with a radius of 16 for full-size content windows and 0 for a full-screen main window. Clip the background and content together |
| Lists | Use 12–18 points of horizontal padding on each side, or 24 for settings forms. Separate groups with spacing and secondary headings. Avoid nesting layers of cards |
| Selected row | Reuse `GlassListRow`. Draw a 12% `labelColor` overlay with a corner radius of 8 across the visible width. For rows with group headings, set `itemHeight` so only the item is highlighted |
| Titles and descriptions | Use the system font at 13 for Workspaces, 12 for Desks and main-area Tabs, and 11 for sidebar Tabs and supporting text. Use `labelColor` for primary text and `secondaryLabelColor` for descriptions. Terminal and file content use the global content font |
| Icons | Use SF Symbols. Match content icons to the title weight. Use 11 pt Medium for status icons and 6 pt for unread dots. Leave a generous click target |
| Motion | Reuse `HoverFade` with no delay, 90 ms on entry and 120 ms on exit. Cancel pending hide actions if the pointer quickly reverses direction. Switch immediately when Reduce Motion is on |

**Four list states**

1. With data, start at the top of the safe area. Keep group headings outside the row selection area and calculate counts from the filtered results.
2. With no data, center a muted symbol and a short description horizontally and vertically in the available content area. Offer one action if the next step is clear.
3. When a search has no matches, preserve the query and input focus and let users clear the filter. Distinguish loading from an empty result.
4. If loading fails, identify the affected item and explain what the user can do. Preserve input or drafts. Explain the scope of irreversible actions before they run. In read-only mode, keep content available for browsing, mark the title as read-only, disable write actions and explain why.

## 4. Navigation, selection and status

The sidebar follows Workspace → Desk → Tab. Pane and Split describe layout. A Workspace can have an optional root directory. A Desk has no directory setting. See [Workspace folders](WORKSPACE-ROOT.md).

Each Desk classifies its own Tabs into two groups and remembers its last focus across Desk and window switches.

- **Always Visible Tabs** include the last focused Tab on the Desk, Tabs with an explicit status (including Idle) and Tabs with unread notifications. A Tab that meets several conditions appears once.
- **Regular Tabs** are all other Tabs. A Tab visible in another pane can still belong to this group.

**When expanded**, a Desk lists its always-visible Tabs in their original order. Click `+N` to reveal regular Tabs. Collapsing and expanding the Desk again restores the shorter list. Even a Desk with only one Tab can be expanded or collapsed manually. The context menu offers the same actions.

| Action | Mouse | Default shortcut for the current Desk |
|---|---|---|
| Show or hide regular Tabs | Click `+N` to the right of the title to show all Tabs. Click `−N` in the same place to hide regular Tabs. The button is hidden when the Desk is collapsed or has no regular Tabs | ⌃⌘] (`toggleDesk`) works when there are regular Tabs. On a collapsed Desk, it expands the Desk and shows all Tabs |
| Collapse or expand the whole group | Double-click the Desk title to select it and toggle its contents, or click the arrow to keep the current selection | ⌃⌥⌘] (`toggleDeskDisclosure`) |

**Settings → General** has two independent options, both on by default. The corresponding [configuration keys](CONFIGURATION.md) are in the `sidebar` group of `settings.jsonc`.

- **Auto-collapse desks with one always-visible tab** (`sidebar.autoCollapseSingleVisibleTab`). Collapse the Desk automatically when it has exactly one always-visible Tab. Expand it when a second one appears. A manually expanded Desk stays expanded when the sidebar refreshes. A manually collapsed Desk stays collapsed.
- **Show the only always-visible tab inline in a collapsed desk** (`sidebar.inlineSingleVisibleTab`). When a collapsed Desk has exactly one always-visible Tab, show the Tab title in a secondary color beside the Desk title. If the display text matches, draw the title once and keep the original Tab title in the tooltip. Keep both status icons and a separate unread dot for the Tab. The pencil, close button and title double-click act on the Desk. The Tab submenu in the context menu acts on the Tab.

A collapsed Workspace or Desk shows a count of Tabs with unread notifications. An inline row shows the Tab's unread dot directly. Expanding or collapsing sidebar items leaves the main layout, Desk and Tab cycling order and session lifetimes unchanged.

**Numbered sidebar navigation** assigns ⌘1–9 to the first nine targets from top to bottom in the current window's sidebar. Each listed Tab under an expanded Desk takes one number. Each collapsed Desk, including one with an inline Tab, also takes one number. Jumping to a collapsed Desk restores its last focus and keeps it collapsed. Skip Workspace headings, everything inside collapsed Workspaces, expanded Desk headings and hidden regular Tabs. Scrolling or hiding the sidebar preserves the numbers. ⌃⌘1–9 follows Workspace order independently.

| Tab state | Title and content icon in the main area | Title and content icon on a separate sidebar Tab row |
|---|---|---|
| Hidden | Secondary color, regular weight | Secondary color, regular weight |
| Visible, unfocused | Normal brightness, bold, no border | Secondary color, regular weight |
| Visible, focused | Normal brightness, bold, soft gray rounded background | Normal brightness, regular weight, short vertical accent line on the left |

- Brighten and bold the title and icon together for selected Workspaces and Desks. The entire current Desk group may have a subtle highlight. Keep the Workspace disclosure arrow visible. Reveal the Desk arrow on hover.
- Keep every Tab in the main tab bar. Show the content type icon, title, selection and focus there. Reserve task statuses and unread dots for the sidebar. Each pane scrolls its tab bar horizontally and independently. Size Tabs to their titles within 108–240 pt. Compress longer titles first. When minimum widths no longer fit, reserve a fixed button for the pane’s Tab list and keep one complete Tab visible even in a narrower viewport. Truncate long titles at the end. Scroll the target into view on a switch. Background updates must preserve manual scrolling.
- A separate sidebar Tab row is 22 points high and indented 13 points from its Desk. Omit hierarchy connector lines. The left icon shows status when set and content type otherwise. Clicking the icon lets the user edit the status.
- Color sidebar status icons independently. Use a separate dot in the system accent color for unread notifications. Include the full title and status in tooltips and accessibility hints. Marking notifications as read leaves the status intact.
- For unsaved files, prefix visible Tab titles in the main area and sidebar with `•`. Include **Edited** in tooltips and accessibility names. Set the window's `isDocumentEdited` accordingly. Keep this marker separate from the stored title, status and unread dot. It has no effect on whether a Tab is always visible.
- Simplify recognizable terminal titles in automatic mode. For local paths, show the shell name and last directory component. For remote paths, retain the user and host. For recognized Codex and OpenCode titles containing paths, the program name alone can suffice. Show the original title on hover. Preserve manual titles, filenames, fixed titles and directory-only mode.
- Reuse `StatusAppearance` in the sidebar and Activity groups. Use a waveform for running, a crescent moon for idle, an hourglass for waiting, a checkmark for done, a slashed bolt for failed, a triangle for warning and a tag for custom statuses. Localize built-in names and preserve user-defined text. See [notifications and status](NOTIFICATIONS.md).

## 5. Interaction and accessibility

- Prefer existing menus, configurable shortcuts and native controls. Give every primary action a discoverable mouse target. Offer menu or keyboard access to hover actions. Place Edit on the inside and Close on the outside. Hidden controls must let clicks pass through.
- When an overlay opens, focus its primary input. Use the arrow keys to select, Return to perform the action and Esc to cancel. On cancellation, restore the original input position. After a successful jump, focus the target. Background updates must leave focus alone.
- Follow the existing confirmation and repeated-shortcut rules for closing terminals and quitting the app. Permanent deletion, discarding unsaved content and forced termination require explicit risk warnings and their own confirmation behavior. Preserve input method composition and pass terminal keystrokes through.
- Provide English and Chinese interface text, tooltips and accessibility names through `localized`. Give icon buttons readable names and convey status through more than color alone. Leave content and user titles untranslated.
- Expose each pane's tab bar as a separate accessibility Tab group. Selection means the pane is displaying that Tab. Activation switches to the corresponding pane and Tab. Terminals supply visible text and UTF-16 ranges on demand. Let Ghostty search history to avoid copying the entire scrollback buffer.
- Use the same document capability checks for the file toolbar, menus and shortcuts. Keep **Open in External App** and **Open With…** available in Quick Look and on load failure screens. Disable Save and Toggle Preview when unavailable. Preserve the Files query and selection across language changes.
- If the file on disk conflicts with the version being edited, retain the draft and offer **Save as New File**. After successfully creating a copy in the same directory, switch the original Tab to the copy, keep its Tab ID and direct subsequent saves to the copy. On cancellation or write failure, preserve the edits and leave external changes intact.

### Automatic detection

The same effective inputs and file system structure should yield the same result. Let users inspect the reasoning, choose a value manually and return to automatic mode. If detection fails, explain why and allow an empty result. Detection must leave existing sessions untouched and avoid loading project code or starting a background index. See [Workspace folders](WORKSPACE-ROOT.md) and [automatic titles](WORKSPACE-ROOT.md#automatic-titles).

### Shortcut hints

Give frequent actions a discoverable keyboard shortcut. Register actions, defaults and localized names in [`NomooShortcuts`](../Sources/FileEditorPreferences.swift). Main window menus, the command palette and shortcuts share the same availability checks and execution logic. Keep local bindings within their auxiliary window and give priority to input methods, text editing and closing the window. Preserve user bindings when a default conflicts with them. See [keyboard shortcuts](KEYBINDINGS.md).

| Location | Display rules |
|---|---|
| Files, command palette, Activity and Workspace History | Use [`ShortcutHint`](../Sources/WindowGlass.swift) at the bottom. Show only available actions. Hide selection and open hints when there are no results. Reserve Return for line breaks while the editor has focus |
| Editor toolbar | Keep icons, text and shortcuts on one row, adjusting what appears to fit the width. Show the formatting hint only for editable source that supports formatting |
| Sidebar | Show navigation numbers and hints for actions at the bottom while the relevant modifiers are held. Hide them on release. Use the existing leading indent for ⌘1–9. Place Workspace shortcuts and longer custom combinations at the end of the row. Use the same rules for numbering and navigation |
| Terminal content and Tab titles | Avoid persistent hints. Only the current Tab's close button shows the current close shortcut. Split action hints follow focus |
| Confirmation dialogs | Use native buttons. Show Return only on the actual default action. Show Esc or the available close shortcut on Cancel |

- Use system symbols for fixed navigation keys. Read configurable shortcuts from `NomooShortcuts.current`. Refresh hints after a binding change or reload and hide them when unbound. Keep shortcuts and names complete. If space runs out, drop lower-priority hints first.
- Use AppKit's `toolTip` with a default delay of 220 ms and respect existing user settings. Buttons can call `NomooShortcuts.tooltip(localized("Split Right"), "splitRight")`. Keep action names in titles and accessibility names. Also retain paths, user titles, statuses and unread descriptions.

### Closing and focus

| Window | Close shortcut (default ⌘W) and Esc | Focus after closing |
|---|---|---|
| Settings, Workspace History, Activity | Close the current auxiliary window | Return to the previous window and its visible input control. Follow the target after reopening a Workspace or jumping successfully |
| Files, Quick Open, Recent Files | Request a native close and handle unsaved changes first | Stay in the editor if the save prompt is canceled. Return to the originating pane on close or focus the target when opening a file |
| Command palette | Cancel only the current sheet | Return to the original input on cancel. Run the command on confirmation |
| Rename, status, save, delete and other dialogs | Trigger the designated cancel or keep action. Consume the event before it reaches the parent window | Stay in the owning window. Default to Cancel for permanent deletion |
| Confirm terminal close or app quit | Esc cancels. Press the original close or quit shortcut again to confirm under the existing rules. Ignore key auto-repeat | Keep the original session on cancellation |

For new auxiliary windows, reuse `AuxiliaryWindow.present(from:)` or `AuxiliaryPanel` from [WindowGlass.swift](../Sources/WindowGlass.swift). Identify the safe button explicitly with `NomooAlert.addCancelButton` so its behavior is independent of translated labels. Read the close shortcut from `closeFocusedItem`. During composition, the input method gets first use of Esc. Keep native AppKit behavior for system file, app and color pickers.

## 6. Checklist for new views

Choose the checks relevant to the change. For visual changes, inspect the complete window as rendered by the running app.

- [ ] Describe the existing view pattern and shared components you reused. Check the default appearance, a custom wallpaper and a high-contrast tint. Verify that open windows update together during preview and reload.
- [ ] Switch between Light, Dark and Follow System. Check appearance and interaction with Reduce Transparency, Increase Contrast and Reduce Motion.
- [ ] Inspect all four corners and the title bar. Look for black strips, breaks in the rounded outline, duplicate backgrounds or obscured controls. Capture the entire window for native title bars. A `contentView` screenshot alone leaves out the system title and window controls.
- [ ] Check the empty state, first row, selection, loss of focus and last row after scrolling. Look for opaque gray blocks. Verify that group headings stay outside the selection and the right corners remain rounded.
- [ ] Check the narrowest supported width, English and Chinese, long titles, hover states and keyboard focus. Open, cancel and reopen the view. Verify terminal input and the original session still work.
- [ ] Use VoiceOver to verify names, selection and activation targets. With Chinese input candidates visible, check that Esc cancels composition first and that confirming a candidate neither opens a file nor closes a window.
- [ ] Run the relevant functional tests from [routine testing](../Tests/README.md). Include redacted screenshots of the affected views or the results of actual checks in the PR. List any scenarios left untested.
