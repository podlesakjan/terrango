import React from 'react';
import { IncomingAttackAlert } from '../types/game';
import { ShieldAlert, Crosshair } from 'lucide-react';

interface AttackAlertBannerProps {
  alerts: IncomingAttackAlert[];
  onFocusHex: (h3Index: string) => void;
  onDismiss: (index: number) => void;
}

export const AttackAlertBanner: React.FC<AttackAlertBannerProps> = ({
  alerts,
  onFocusHex,
  onDismiss,
}) => {
  if (alerts.length === 0) return null;

  return (
    <div className="absolute top-4 left-1/2 -translate-x-1/2 z-40 flex flex-col gap-2 max-w-lg w-full px-4">
      {alerts.map((alert, idx) => (
        <div
          key={idx}
          className="bg-red-950/90 border border-red-500/80 backdrop-blur-md rounded-xl p-3 text-red-100 shadow-2xl flex items-center justify-between animate-pulse"
        >
          <div className="flex items-center gap-3">
            <ShieldAlert className="w-6 h-6 text-red-400 shrink-0" />
            <div>
              <div className="text-xs font-bold uppercase tracking-wider text-red-400">
                Territory under attack!
              </div>
              <div className="text-sm font-semibold">
                Enemy <span className="text-white font-bold">{alert.attackerName}</span> is attacking{' '}
                <span className="text-white font-bold">{alert.territoryName}</span>
              </div>
            </div>
          </div>

          <div className="flex items-center gap-2">
            <button
              onClick={() => onFocusHex(alert.defendingH3Index)}
              className="bg-red-800 hover:bg-red-700 text-white text-xs px-2.5 py-1.5 rounded flex items-center gap-1 font-semibold"
            >
              <Crosshair className="w-3.5 h-3.5" /> Locate
            </button>
            <button
              onClick={() => onDismiss(idx)}
              className="text-red-400 hover:text-white text-sm px-1.5"
            >
              ✕
            </button>
          </div>
        </div>
      ))}
    </div>
  );
};
