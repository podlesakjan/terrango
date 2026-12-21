import React, { useEffect, useRef, useState } from 'react';
import L from 'leaflet';
import { cellToBoundary, latLngToCell, gridDisk } from 'h3-js';
import { MapHexagonView } from '../types/game';
import { HEX_THEME } from '../config/hexTheme';
import { MAP_CONFIG } from '../config/mapConfig';

interface TacticalMapProps {
  hexagons: Map<string, MapHexagonView>;
  selectedHexIndex: string | null;
  onSelectHex: (h3Index: string) => void;
  onBoundsChanged: (visibleIndexes: string[]) => void;
}

const mapboxToken = import.meta.env.VITE_MAPBOX_ACCESS_TOKEN || '';
const rawStyleUri =
  import.meta.env.VITE_MAPBOX_STYLE_URI ||
  import.meta.env.VITE_MAPBOX_STYLE_URI ||
  'mapbox://styles/mapbox/dark-v11';
const defaultZoom =
  Number(import.meta.env.VITE_MAP_DEFAULT_ZOOM) || MAP_CONFIG.defaultZoom;

// Extract style ID from format mapbox://styles/{owner}/{styleId} or {owner}/{styleId}
const styleId = rawStyleUri.replace('mapbox://styles/', '').trim();

export const TacticalMap: React.FC<TacticalMapProps> = ({
  hexagons,
  selectedHexIndex,
  onSelectHex,
  onBoundsChanged,
}) => {
  const mapContainerRef = useRef<HTMLDivElement>(null);
  const mapInstanceRef = useRef<L.Map | null>(null);
  const polygonLayersRef = useRef<Map<string, L.Polygon>>(new Map());
  const debounceTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const [isZoomedOut, setIsZoomedOut] = useState(false);

  // Initialize Leaflet map
  useEffect(() => {
    if (!mapContainerRef.current || mapInstanceRef.current) return;

    const map = L.map(mapContainerRef.current, {
      zoomControl: false,
      attributionControl: false,
    }).setView(
      [MAP_CONFIG.defaultCenter.lat, MAP_CONFIG.defaultCenter.lng],
      defaultZoom,
    );

    L.control.zoom({ position: 'bottomright' }).addTo(map);

    // Mapbox Raster Tiles via Styles API
    L.tileLayer(
      `https://api.mapbox.com/styles/v1/${styleId}/tiles/512/{z}/{x}/{y}@2x?access_token=${mapboxToken}`,
      {
        maxZoom: 19,
        tileSize: 512,
        zoomOffset: -1,
        attribution: '© Mapbox © OpenStreetMap',
      },
    ).addTo(map);

    const updateVisibleHexes = () => {
      const zoom = map.getZoom();
      const zoomedOut = zoom <= MAP_CONFIG.zoomedOutThreshold;
      setIsZoomedOut(zoomedOut);

      if (zoomedOut) {
        return;
      }

      const center = map.getCenter();
      try {
        const centerIndex = latLngToCell(
          center.lat,
          center.lng,
          MAP_CONFIG.h3Resolution,
        );
        const radius = MAP_CONFIG.getDiskRadius(zoom);
        const disk = gridDisk(centerIndex, radius);
        onBoundsChanged(disk);
      } catch {
        // Ignored if out of bounds
      }
    };

    const debouncedUpdate = () => {
      if (debounceTimerRef.current) {
        clearTimeout(debounceTimerRef.current);
      }
      debounceTimerRef.current = setTimeout(
        updateVisibleHexes,
        MAP_CONFIG.viewportSyncDebounceMs,
      );
    };

    map.on('moveend', debouncedUpdate);
    map.on('zoomend', debouncedUpdate);
    mapInstanceRef.current = map;
    updateVisibleHexes();

    return () => {
      if (debounceTimerRef.current) {
        clearTimeout(debounceTimerRef.current);
      }
      map.remove();
      mapInstanceRef.current = null;
    };
  }, []);

  // Synchronize Leaflet Polygons with hexagonal state
  useEffect(() => {
    const map = mapInstanceRef.current;
    if (!map) return;

    if (isZoomedOut) {
      polygonLayersRef.current.forEach((layer) => layer.remove());
      polygonLayersRef.current.clear();
      return;
    }

    const currentLayerKeys = new Set(polygonLayersRef.current.keys());

    hexagons.forEach((hex, h3Index) => {
      currentLayerKeys.delete(h3Index);
      const isSelected = selectedHexIndex === h3Index;
      const isFree = !hex.color;

      let color = hex.color ?? HEX_THEME.stroke.free;
      let fillColor = hex.color ?? HEX_THEME.fill.free;
      let fillOpacity = isFree ? HEX_THEME.opacity.fillFree : HEX_THEME.opacity.fillDefault;

      if (isSelected) {
        color = HEX_THEME.stroke.selected;
        fillOpacity = HEX_THEME.opacity.fillSelected;
      }

      const existingLayer = polygonLayersRef.current.get(h3Index);

      if (existingLayer) {
        existingLayer.setStyle({
          color,
          fillColor,
          fillOpacity,
          weight: isSelected ? HEX_THEME.weight.selected : HEX_THEME.weight.default,
        });
      } else {
        try {
          const boundary = cellToBoundary(h3Index);
          const latLngs = boundary.map(([lat, lng]) => [lat, lng] as [number, number]);

          const polygon = L.polygon(latLngs, {
            color,
            fillColor,
            fillOpacity,
            weight: isSelected ? HEX_THEME.weight.selected : HEX_THEME.weight.default,
          });

          polygon.on('click', () => onSelectHex(h3Index));
          polygon.addTo(map);
          polygonLayersRef.current.set(h3Index, polygon);
        } catch {
          // invalid H3 index
        }
      }
    });

    // Clean up polygons no longer present
    currentLayerKeys.forEach((key) => {
      const layer = polygonLayersRef.current.get(key);
      if (layer) {
        layer.remove();
        polygonLayersRef.current.delete(key);
      }
    });
  }, [hexagons, selectedHexIndex, isZoomedOut, onSelectHex]);

  return (
    <div className="relative w-full h-full">
      <div ref={mapContainerRef} className="w-full h-full z-0" />
      <div className="absolute top-4 left-4 z-10 bg-slate-900/80 backdrop-blur-md px-3 py-1.5 rounded-lg border border-slate-700 text-xs font-mono text-slate-300">
        Uber H3 Grid (Res {MAP_CONFIG.h3Resolution}) • Desktop Tactical View
      </div>
      {isZoomedOut && (
        <div className="absolute bottom-12 left-1/2 -translate-x-1/2 z-10 bg-black/75 backdrop-blur-md text-white text-xs px-4 py-2 rounded-lg border border-slate-700">
          Zoom in to see the battlefield
        </div>
      )}
    </div>
  );
};
