// Port of Hydrawave3/apps/web/src/anatomy/setColors.js — the per-set palette.
//
// The v6 prototype's brand set tones (`hydrawav3-v5/60-padmap.js` TONES),
// replacing the earlier Okabe-Ito yellow/blue/green (Jul 25 review) — chosen
// 2026-11-13 to match v6. The Sun-Moon connecting arc of each set still takes
// that set's colour.
// `setIndex` is 0-BASED in every marker builder on both platforms, so index 0
// is Set 1. Sets 4+ are headroom — nothing in the corpus authors more than 3.
//
// The Flutter side must agree: `kAnatomySetColors` in the pad map screen mirrors
// this array, because "matching set colours" only means anything if the legend,
// the chips and the 3D badges all say the same thing.

export const SET_COLORS = [
  0xc69e83, // Set 1 — copper
  0x4e8c92, // Set 2 — teal
  0x86a487, // Set 3 — sage
  0xb8765a, // Set 4 — clay
  0x6f7fb0, // Set 5 — slate blue
  0xc9a96e, // Set 6 — sand
  0xa07f98, // Set 7 — mauve
  0x5e7a89, // Set 8 — steel
];

export function perfSetColor(setIndex) {
  const n = SET_COLORS.length;
  return SET_COLORS[(((Number(setIndex) || 0) % n) + n) % n];
}

export function perfSetColorCss(setIndex) {
  return `#${perfSetColor(setIndex).toString(16).padStart(6, "0")}`;
}
