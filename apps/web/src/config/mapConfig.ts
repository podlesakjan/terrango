/**
 * Web Map Configuration Constants.
 * Specification source: docs/map-config.md
 */

export const MAP_CONFIG = {
  defaultCenter: {
    lat: 50.0755,
    lng: 14.4378,
  },
  defaultZoom: 15.2,
  zoomedOutThreshold: 11.0,
  h3Resolution: 9,

  // Timing
  viewportSyncDebounceMs: 350,

  // Radius for visible hexes disk based on zoom level
  getDiskRadius(zoom: number): number {
    if (zoom < 13.0) return 6;
    if (zoom < 14.5) return 5;
    return 4;
  },
} as const;
