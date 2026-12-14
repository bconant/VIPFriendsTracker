# VIP friends tracker

VIP Friends Tracker is a WoW Forever addon that shows small, circular portraits for the friends you choose to watch. They can be character friends or Battle.net friends. Online friends show in full color; offline friends are greyed out and dimmed. Click a portrait to invite that friend to your group.

## Setup

1. Copy this folder, containing `VIPFriendsTracker.toc` and `VIPFriendsTracker.lua`, into `World of Warcraft/_forever_/Interface/AddOns/VIPFriendsTracker/`. The folder name must match the `.toc` name.
2. Make sure each person is on your in-game friends list or your Battle.net friends list.
3. Reload the UI with `/reload`.
4. Add friends with `/vip add`:
   - Character friends: `/vip add Firstname Lastname` (no realm suffix needed).
   - Battle.net friends: `/vip add Name#1234`, or just `/vip add Name` for the part of the BattleTag before the `#`.

## Commands

- `/vip` (or `/vip options`) opens the settings page. It is also under Options > AddOns > VIP Friends Tracker.
- `/vip list` shows each watched friend's online and group status.
- `/vip debug <name>` shows what the addon matched. If nothing matched, it lists every friend and the key to match it by.
- `/vip remove <name>` stops watching someone.
- `/vip layout horizontal` or `/vip layout vertical` chooses how the portraits are arranged.
- `/vip reset` moves the tracker back to the center of the screen.
- Click a portrait to invite. Hold Shift and drag to move the tracker; its position is saved.

## Portraits

- A friend in your group shows their real character portrait.
- Otherwise the addon uses a race icon once it knows the friend's race and gender, then a class icon, then a question mark.
- Race, gender and class are saved once known, so offline friends keep their icon.

A Battle.net friend counts as online only when they are logged in to this same game. If they are online in another Blizzard game, the tooltip says so.

The addon targets WoW Forever's Camelot client (`Interface: 16001`).

## In your group

- A VIP friend who is online and in your group gets a softly pulsing ring (blue by default) around their portrait.
- A small arrow under their portrait points toward them, like a waypoint arrow, and the tooltip shows how many yards away they are. In vertical layout the arrow sits to the right of the portrait. The arrow fades when you're within 5 yards. It hides where the game doesn't share positions, such as inside dungeons and raids, or when they're on another continent.

## Options

The options page (Options > AddOns > VIP Friends Tracker, or `/vip`) lets you:

- Turn the glowing ring, the direction arrows and the "came online" chat alerts on or off.
- Switch between horizontal and vertical layout.
- Lock the tracker so Shift-drag doesn't move it.
- Change the tracker size (50%–200%) and reset its position.
- Change the arrow size (8–40 px).
- Change the ring color (color picker, or Default for the original blue), the ring thickness (1–8 px) and the glow intensity (0% for no halo, up to 200% for an extra-bright halo).
- Add and remove watched friends, and see each one's current status.
