import React, { useState } from 'react';
import { HexDetail, HexDetailOwnedPayload } from '../types/game';
import { socketService } from '../services/socket';
import { Shield, Send, Users, AlertTriangle, Crown } from 'lucide-react';

interface HexContextPanelProps {
  detail: HexDetail | null;
  onClose: () => void;
}

export const HexContextPanel: React.FC<HexContextPanelProps> = ({ detail, onClose }) => {
  const [reinforceCount, setReinforceCount] = useState<number>(1);
  const [sacrificeSupport, setSacrificeSupport] = useState<boolean>(true);

  if (!detail) return null;

  if (detail.state === 'FREE') {
    return (
      <div className="absolute right-4 top-20 w-80 bg-slate-900/95 backdrop-blur-md border border-slate-700 rounded-xl p-4 shadow-2xl z-20">
        <div className="flex justify-between items-center mb-3">
          <span className="text-xs uppercase font-bold text-slate-400">Free Sector</span>
          <button onClick={onClose} className="text-slate-400 hover:text-white">✕</button>
        </div>
        <p className="text-sm font-mono text-slate-300 break-all mb-4">{detail.h3Index}</p>
        <div className="p-3 bg-slate-800/80 rounded-lg text-xs text-amber-400 flex items-start gap-2">
          <AlertTriangle className="w-4 h-4 shrink-0 mt-0.5" />
          <span>Occupying a free sector requires physical presence on site with the mobile app.</span>
        </div>
      </div>
    );
  }

  if (detail.state === 'ENEMY') {
    return (
      <div className="absolute right-4 top-20 w-80 bg-slate-900/95 backdrop-blur-md border border-red-500/40 rounded-xl p-4 shadow-2xl z-20">
        <div className="flex justify-between items-center mb-3">
          <span className="text-xs uppercase font-bold text-red-400">Enemy Territory</span>
          <button onClick={onClose} className="text-slate-400 hover:text-white">✕</button>
        </div>
        <h3 className="text-lg font-bold text-white mb-1">{detail.ownerName}</h3>
        <p className="text-xs font-mono text-slate-400 break-all mb-3">{detail.h3Index}</p>
        <div className="bg-red-950/40 border border-red-800/50 p-3 rounded-lg mb-4 text-xs text-red-200">
          Fog of war: <span className="font-semibold">{detail.fogOfWar}</span>
        </div>
        <div className="p-3 bg-slate-800/80 rounded-lg text-xs text-amber-400 flex items-start gap-2">
          <AlertTriangle className="w-4 h-4 shrink-0 mt-0.5" />
          <span>Attacking and scouting cannot be performed from the web. You must visit in person using the mobile app.</span>
        </div>
      </div>
    );
  }

  const owned = detail as HexDetailOwnedPayload;
  const isOutpost = owned.territory.type === 'OUTPOST';
  const totalWarriorsInReserve = owned.reserve
    .filter((b) => b.type === 'WARRIOR')
    .reduce((sum, b) => sum + b.count, 0);

  const handleSendReinforcements = () => {
    if (reinforceCount <= 0 || totalWarriorsInReserve < reinforceCount) return;

    socketService.sendReinforcements(
      owned.h3Index,
      [{ type: 'WARRIOR', count: reinforceCount }],
      isOutpost && sacrificeSupport ? 1 : null,
    );
  };

  return (
    <div className="absolute right-4 top-20 w-88 bg-slate-900/95 backdrop-blur-md border border-sky-500/40 rounded-xl p-4 shadow-2xl z-20">
      <div className="flex justify-between items-center mb-2">
        <div className="flex items-center gap-1.5">
          <span className="text-xs uppercase font-bold text-sky-400">
            {isOutpost ? 'Outpost Territory' : 'Home Territory'}
          </span>
          {owned.isCenter && <Crown className="w-4 h-4 text-amber-400" />}
        </div>
        <button onClick={onClose} className="text-slate-400 hover:text-white">✕</button>
      </div>

      <h3 className="text-lg font-bold text-white mb-1">{owned.territory.name}</h3>
      <p className="text-xs font-mono text-slate-400 break-all mb-3">{owned.h3Index}</p>

      <div className="grid grid-cols-2 gap-2 mb-4">
        <div className="bg-slate-800/80 p-2.5 rounded-lg border border-slate-700">
          <div className="text-[10px] text-slate-400 uppercase flex items-center gap-1">
            <Users className="w-3 h-3 text-sky-400" /> Garrison
          </div>
          <div className="text-lg font-bold text-white mt-0.5">
            {owned.garrison.soldierCount}
            {owned.garrison.totalBs && (
              <span className="text-xs text-slate-400 ml-1 font-normal font-mono">
                ({owned.garrison.totalBs} BS)
              </span>
            )}
          </div>
        </div>

        <div className="bg-slate-800/80 p-2.5 rounded-lg border border-slate-700">
          <div className="text-[10px] text-slate-400 uppercase flex items-center gap-1">
            <Shield className="w-3 h-3 text-emerald-400" /> Defense Bonus
          </div>
          <div className="text-lg font-bold text-emerald-400 mt-0.5">
            +{owned.backgroundBonusPercent}%
          </div>
        </div>
      </div>

      {/* Logistics / Reinforcements (Remote Defense) */}
      <div className="bg-slate-800/60 p-3 rounded-lg border border-slate-700">
        <h4 className="text-xs uppercase font-bold text-slate-300 flex items-center gap-1.5 mb-2">
          <Send className="w-3.5 h-3.5 text-sky-400" /> Send reinforcements from reserve
        </h4>

        <div className="flex items-center justify-between text-xs text-slate-300 mb-2">
          <span>Available reserves:</span>
          <span className="font-bold text-white">{totalWarriorsInReserve} Warriors</span>
        </div>

        <div className="flex items-center gap-2 mb-3">
          <input
            type="number"
            min={1}
            max={totalWarriorsInReserve}
            value={reinforceCount}
            onChange={(e) => setReinforceCount(Math.max(1, parseInt(e.target.value) || 1))}
            className="w-20 bg-slate-900 border border-slate-700 rounded px-2 py-1 text-sm text-white focus:outline-none focus:border-sky-500"
          />
          <button
            onClick={handleSendReinforcements}
            disabled={totalWarriorsInReserve === 0}
            className="flex-1 bg-sky-600 hover:bg-sky-500 disabled:bg-slate-700 text-white text-xs font-semibold py-1.5 px-3 rounded transition flex items-center justify-center gap-1"
          >
            Deploy Reinforcements
          </button>
        </div>

        {isOutpost && (
          <label className="flex items-center gap-2 text-xs text-slate-400 cursor-pointer">
            <input
              type="checkbox"
              checked={sacrificeSupport}
              onChange={(e) => setSacrificeSupport(e.target.checked)}
              className="rounded bg-slate-900 border-slate-700 text-sky-500 focus:ring-0"
            />
            <span>Sacrifice 1x Support (otherwise 20% transit loss)</span>
          </label>
        )}
      </div>
    </div>
  );
};
