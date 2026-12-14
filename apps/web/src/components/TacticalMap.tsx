import React, { useEffect, useRef } from 'react';
import L from 'leaflet';
import { cellToBoundary, latLngToCell, gridDisk } from 'h3-js';
import { MapHexagonView } from '../types/game';

interface TacticalMapProps {
  hexagons: Map<string, MapHexagonView>;
  selectedHexIndex: string | null;
  onSelectHex: (h3Index: string) => void;
  onBoundsChanged: (visibleIndexes: string[]) => void;
}

export const TacticalMap: React.FC<TacticalMapProps> = ({
  hexagons,
  selectedHexIndex,
  onSelectHex,
  onBoundsChanged,
}) => {
  const mapContainerRef = useRef<HTMLDivElement>(null);
  const mapInstanceRef = useRef<L.Map | null>(null);
  const polygonLayersRef = useRef<Map<string, L.Polygon>>(new Map());

  // Initialize Leaflet map
  useEffect(() => {
    if (!mapContainerRef.current || mapInstanceRef.current) return;

    // Default center: Prague
    const map = L.map(mapContainerRef.current, {
      zoomControl: false,
      attributionControl: false,
    }).setView([50.0755, 14.4378], 15);

    L.control.zoom({ position: 'bottomright' }).addTo(map);

    // Dark futuristics tiles (CartoDB Dark Matter)
    L.tileLayer(
      'https://{s}.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}{r}.png',
      {
        maxZoom: 19,
        subdomains: 'abcd',
      },
    ).addTo(map);

    const updateVisibleHexes = () => {
      const center = map.getCenter();
      // Generate resolution 9 hexagons around current center (radius 4 = ~61 hexes)
      try {
        const centerIndex = latLngToCell(center.lat, center.lng, 9);
        const disk = gridDisk(centerIndex, 4);
        onBoundsChanged(disk);
      } catch {
        // Ignored if out of bounds
      }
    };

    map.on('moveend', updateVisibleHexes);
    mapInstanceRef.current = map;
    updateVisibleHexes();

    return () => {
      map.remove();
      mapInstanceRef.current = null;
    };
  }, []);

  // Synchronize Leaflet Polygons with hexagonal state
  useEffect(() => {
    const map = mapInstanceRef.current;
    if (!map) return;

    const currentLayerKeys = new Set(polygonLayersRef.current.keys());

    hexagons.forEach((hex, h3Index) => {
      currentLayerKeys.delete(h3Index);
      const isSelected = selectedHexIndex === h3Index;

      let color = hex.color ?? '#64748b';
      let fillColor = hex.color ?? '#334155';
      let fillOpacity = 0.35;

      if (isSelected) {
        color = '#38bdf8';
        fillOpacity = 0.65;
      }

      const existingLayer = polygonLayersRef.current.get(h3Index);

      if (existingLayer) {
        existingLayer.setStyle({
          color,
          fillColor,
          fillOpacity,
          weight: isSelected ? 3 : 1.5,
        });
      } else {
        try {
          const boundary = cellToBoundary(h3Index);
          const latLngs = boundary.map(([lat, lng]) => [lat, lng] as [number, number]);

          const polygon = L.polygon(latLngs, {
            color,
            fillColor,
            fillOpacity,
            weight: isSelected ? 3 : 1.5,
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
  }, [hexagons, selectedHexIndex, onSelectHex]);

  return (
    <div className="relative w-full h-full">
      <div ref={mapContainerRef} className="w-full h-full z-0" />
      <div className="absolute top-4 left-4 z-10 bg-slate-900/80 backdrop-blur-md px-3 py-1.5 rounded-lg border border-slate-700 text-xs font-mono text-slate-300">
        Uber H3 Grid (Res 9) • Desktop Tactical View
      </div>
    </div>
  );
};
