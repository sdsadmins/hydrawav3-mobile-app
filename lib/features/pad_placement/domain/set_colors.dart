import 'dart:ui' show Color;

/// Per-set palette, the Flutter port of Hydrawave3
/// `apps/web/src/anatomy/setColors.js`.
///
/// Kept in its own tiny module for the same reason the web does — no widgets, no
/// theme, no 3D — so the set list, the legend, the chips and the AnatomyScene
/// stage can all import it and cannot drift apart. "Matching set colours" only
/// means something if every surface agrees.
///
/// The v6 prototype's brand set tones (`hydrawav3-v5/60-padmap.js` TONES).
/// Replaced the Okabe-Ito yellow/blue/green from the Jul 25 CEO review on
/// 2026-11-13 to match v6; each set's Sun→Moon connecting line still takes
/// that set's colour. `setIndex` is 0-BASED in both marker builders,
/// so index 0 is Set 1. Sets 4+ keep the remaining Okabe-Ito hues; nothing in the
/// corpus authors more than 3 sets today, so those are headroom.
///
/// Deliberately NOT `RefPalette.set1/2/3`, which is a theme token used elsewhere
/// and has no reason to follow the 3D viewer.
const List<Color> kAnatomySetColors = [
  Color(0xFFC69E83), // Set 1 — copper
  Color(0xFF4E8C92), // Set 2 — teal
  Color(0xFF86A487), // Set 3 — sage
  Color(0xFFB8765A), // Set 4 — clay
  Color(0xFF6F7FB0), // Set 5 — slate blue
  Color(0xFFC9A96E), // Set 6 — sand
  Color(0xFFA07F98), // Set 7 — mauve
  Color(0xFF5E7A89), // Set 8 — steel
];

/// The colour for a 0-based set index, wrapping like the web's `perfSetColor`.
Color anatomySetColor(int setIndex) {
  final n = kAnatomySetColors.length;
  return kAnatomySetColors[((setIndex % n) + n) % n];
}
