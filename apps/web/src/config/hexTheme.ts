/**
 * Web Map (Leaflet) Hexagon Color Palette and Styling Configuration.
 * Specification source: docs/hex-colors.md
 */

export const HEX_THEME = {
  fill: {
    owned: '#2196F3',
    enemy: '#E53935',
    free: '#334155',
  },
  stroke: {
    owned: '#2196F3',
    enemy: '#E53935',
    free: '#64748B',
    selected: '#38BDF8',
  },
  weight: {
    default: 1.5,
    selected: 3.0,
  },
  opacity: {
    fillDefault: 0.35,
    fillSelected: 0.65,
  },
} as const;
