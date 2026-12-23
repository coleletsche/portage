# Portage 1.1.0 · Transfer design review

The task is to copy a selection into a new folder inside an existing NTFS directory, check progress and find the verified copy. Each comparison shows the working 1.0.3 view on the left and 1.1.0 on the right.

## 1. Add files — clear

The old drop zone was already easy to find. The surrounding headline, subtitle and reassurance repeated the action and pushed the destination down. The whole drop target now opens the picker. The native folder icon and larger prompt mark the primary action. A single line explains what to connect when no drive is available.

![Empty queue in dark mode](Docs/Review/01-add.png)

## 2. Choose a destination — improved

The old layout showed a disk identifier and a name field but gave no way to choose a parent. The new layout groups the volume, available space, parent path and editable name. Browse opens the Mac folder picker. Reset returns to the top level. A keyboard user can use ⌘O for sources and ⌘B for the destination. The disk identifier remains available in the drive menu.

![Queue and nested parent in light mode](Docs/Review/02-destination.png)

The [first pass](Docs/Review/first-pass.png) exposed two P2 issues. The name looked like static text and the Copy button was active before counting finished. The final view restores an outlined field and gates Copy on the selection summary. The footer above shows the measured count and size after scanning the project sample. The [narrow-window check](Docs/Review/05-small.png) shows the pending state with Copy disabled. Long paths retain the end of the path and a tooltip exposes the full value. The confirmation shows the combined destination.

## 3. Copy and verify — legible

The old view kept disabled controls onscreen and restricted progress to the bottom strip. The ring gives the percentage a stable central position. The stage, active file and destination remain visible. The number includes both copying and read-back verification. Format tests cover trailing zeroes, rounding and the boundary below 100%.

![Copy progress in dark mode](Docs/Review/03-progress.png)

## 4. Find the result — clear

Previously the empty queue dominated the success state. The new view gives the verification result and destination priority. Show in Finder and New Transfer are separate actions. The Finder path was checked by reading back a file from a second nested transfer on a mounted virtual disk.

![Completion in light mode](Docs/Review/04-complete.png)

## Evidence and limits

- These are fresh offscreen renders of native SwiftUI views with sample data. The source is the tagged 1.0.3 view. The implementation is the 1.1.0 view. Both sides use 610 × 585 points, 1220 × 1170 pixels at 2×, normalized to 610 × 585 pixels per panel for comparison. The narrow check uses 530 × 540 points. No browser or CSS sizing applies.
- Full views and the destination rows were compared at matching dimensions. The native system font, rounded headings and monospaced numbers preserve hierarchy without custom font dependencies. The compact header, aligned fields, wider removal targets and darker secondary labels improve scanning. Teal marks the actions and the progress ring. The original app icon, native file icons and SF Symbols remain sharp at the tested sizes. The new folder and success states deliberately add path information absent from the original.
- The folder picker is a system dialog. Live pointer interaction, VoiceOver, actual keyboard focus order and physical media writes were outside this visual check. Validation and nested transfers were exercised programmatically. No full accessibility certification is implied.

**Visual QA**  
final result: passed
