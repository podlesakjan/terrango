import React, { useState } from 'react';
import { HexDetail, HexDetailOwnedPayload, SoldierType } from '../types/game';
import { socketService } from '../services/socket';
import { Shield, Send, Users, AlertTriangle, Crown, ArrowDownToLine, ArrowUpFromLine, Radio, Eye } from 'lucide-react';

interface HexContextPanelProps {
  detail: HexDetail | null;
  onClose: () => void;
}

export const HexContextPanel: React.FC<HexContextPanelProps> = ({ detail, onClose }) => {
  const [activeTab, setActiveTab] = useState<'reinforce' | 'withdraw'>('reinforce');
  const [deployType, setDeployType] = useState<SoldierType>('WARRIOR');
  const [deployCount, setDeployCount] = useState<number>(1);
  const [withdrawType, setWithdrawType] = useState<SoldierType>('WARRIOR');
  const [withdrawCount, setWithdrawCount] = useState<number>(1);
  const [sacrificeSupport, setSacrificeSupport] = useState<boolean>(true);

  if (!detail) return null;

  if (detail.state === 'FREE') {
    return (
      <div className="absolute right-4 top-20 w-80 bg-slate-900/95 backdrop-blur-md border border-slate-700 rounded-xl p-4 shadow-2xl z-20">
        <div className="flex justify-between items-center mb-3">
          <span className="text-xs uppercase font-bold text-slate-400">Volný sektor</span>
          <button onClick={onClose} className="text-slate-400 hover:text-white">✕</button>
        </div>
        <p className="text-sm font-mono text-slate-300 break-all mb-4">{detail.h3Index}</p>
        <div className="p-3 bg-slate-800/80 rounded-lg text-xs text-amber-400 flex items-start gap-2">
          <AlertTriangle className="w-4 h-4 shrink-0 mt-0.5" />
          <span>Obsazení volného sektoru vyžaduje fyzickou přítomnost na místě s mobilní aplikací.</span>
        </div>
      </div>
    );
  }

  if (detail.state === 'ENEMY') {
    const isJammed = detail.jamming?.hasSupportDefenders === true;
    const jammingLevel = detail.jamming?.jammingLevel ?? 0;
    const intel = detail.scoutIntel;

    return (
      <div className="absolute right-4 top-20 w-84 bg-slate-900/95 backdrop-blur-md border border-red-500/40 rounded-xl p-4 shadow-2xl z-20">
        <div className="flex justify-between items-center mb-3">
          <span className="text-xs uppercase font-bold text-red-400">Nepřátelské území</span>
          <button onClick={onClose} className="text-slate-400 hover:text-white">✕</button>
        </div>
        <h3 className="text-lg font-bold text-white mb-1">{detail.ownerName}</h3>
        <p className="text-xs font-mono text-slate-400 break-all mb-3">{detail.h3Index}</p>

        {/* Intelligence / Radar Jamming status */}
        <div className={`p-3 rounded-lg mb-3 border text-xs ${
          isJammed 
            ? 'bg-amber-950/30 border-amber-800/50 text-amber-200' 
            : 'bg-emerald-950/30 border-emerald-800/50 text-emerald-200'
        }`}>
          <div className="flex items-center gap-1.5 font-semibold mb-1">
            {isJammed ? (
              <>
                <Radio className="w-3.5 h-3.5 text-amber-400" />
                <span>Aktivní rušení radaru (Úroveň {jammingLevel})</span>
              </>
            ) : (
              <>
                <Eye className="w-3.5 h-3.5 text-emerald-400" />
                <span>Čistý signál (0 Support jednotek v obraně)</span>
              </>
            )}
          </div>
          <div className="text-slate-300 font-mono text-[13px] mt-1.5">
            {!isJammed && detail.garrisonCount !== undefined ? (
              <span className="text-emerald-300 font-bold">Přesná síla posádky: {detail.garrisonCount} vojáků</span>
            ) : intel?.status === 'EXACT' && intel.revealedCount !== undefined ? (
              <span className="text-emerald-300 font-bold">Odhalená síla: {intel.revealedCount} vojáků</span>
            ) : intel?.status === 'ESTIMATE' && intel.minCount !== undefined && intel.maxCount !== undefined ? (
              <span className="text-cyan-300 font-bold">Odhad posádky: {intel.minCount}–{intel.maxCount} vojáků (±{intel.errorMarginPercent ?? 15}%)</span>
            ) : (
              <span className="text-slate-400">{detail.fogOfWar}</span>
            )}
          </div>
        </div>

        <div className="p-3 bg-slate-800/80 rounded-lg text-xs text-amber-400 flex items-start gap-2">
          <AlertTriangle className="w-4 h-4 shrink-0 mt-0.5" />
          <span>Útok ani aktivní špionáž nelze provést z webu. Musíte přijít osobně s mobilní aplikací.</span>
        </div>
      </div>
    );
  }

  const owned = detail as HexDetailOwnedPayload;
  const isOutpost = owned.territory.type === 'OUTPOST';

  const reserveWarriors = owned.reserve
    .filter((b) => b.type === 'WARRIOR')
    .reduce((sum, b) => sum + b.count, 0);

  const reserveSupports = owned.reserve
    .filter((b) => b.type === 'SUPPORT')
    .reduce((sum, b) => sum + b.count, 0);

  const availableInReserve = deployType === 'WARRIOR' ? reserveWarriors : reserveSupports;

  const garrisonWarriors = owned.garrison.composition
    .filter((b) => b.type === 'WARRIOR')
    .reduce((sum, b) => sum + b.count, 0);

  const garrisonSupports = owned.garrison.composition
    .filter((b) => b.type === 'SUPPORT')
    .reduce((sum, b) => sum + b.count, 0);

  const availableInGarrison = withdrawType === 'WARRIOR' ? garrisonWarriors : garrisonSupports;

  const handleSendReinforcements = () => {
    if (deployCount <= 0 || availableInReserve < deployCount) return;

    socketService.sendReinforcements(
      owned.h3Index,
      [{ type: deployType, count: deployCount }],
      isOutpost && sacrificeSupport ? 1 : null,
    );
  };

  const handleWithdrawGarrison = () => {
    if (withdrawCount <= 0 || availableInGarrison < withdrawCount) return;

    socketService.modifyGarrison(
      owned.h3Index,
      'WITHDRAW',
      [{ type: withdrawType, count: withdrawCount }],
    );
  };

  return (
    <div className="absolute right-4 top-20 w-88 bg-slate-900/95 backdrop-blur-md border border-sky-500/40 rounded-xl p-4 shadow-2xl z-20">
      <div className="flex justify-between items-center mb-2">
        <div className="flex items-center gap-1.5">
          <span className="text-xs uppercase font-bold text-sky-400">
            {isOutpost ? 'Předsunutá základna (Outpost)' : 'Domovská základna'}
          </span>
          {owned.isCenter && <Crown className="w-4 h-4 text-amber-400" />}
        </div>
        <button onClick={onClose} className="text-slate-400 hover:text-white">✕</button>
      </div>

      <h3 className="text-lg font-bold text-white mb-1">{owned.territory.name}</h3>
      <p className="text-xs font-mono text-slate-400 break-all mb-3">{owned.h3Index}</p>

      {/* Garrison and Bonus summary */}
      <div className="grid grid-cols-2 gap-2 mb-3">
        <div className="bg-slate-800/80 p-2.5 rounded-lg border border-slate-700">
          <div className="text-[10px] text-slate-400 uppercase flex items-center gap-1">
            <Users className="w-3 h-3 text-sky-400" /> Posádka
          </div>
          <div className="text-lg font-bold text-white mt-0.5">
            {owned.garrison.soldierCount}
          </div>
          <div className="text-[11px] text-slate-400 mt-0.5">
            ⚔️ {garrisonWarriors} / 📡 {garrisonSupports}
          </div>
        </div>

        <div className="bg-slate-800/80 p-2.5 rounded-lg border border-slate-700">
          <div className="text-[10px] text-slate-400 uppercase flex items-center gap-1">
            <Shield className="w-3 h-3 text-emerald-400" /> Obranný bonus
          </div>
          <div className="text-lg font-bold text-emerald-400 mt-0.5">
            +{owned.backgroundBonusPercent}%
          </div>
          <div className="text-[11px] text-slate-400 mt-0.5">
            ze sousedních sektorů
          </div>
        </div>
      </div>

      {/* Tabs for Remote Garrison Management */}
      <div className="flex border-b border-slate-800 mb-3">
        <button
          onClick={() => setActiveTab('reinforce')}
          className={`flex-1 pb-2 text-xs font-semibold flex items-center justify-center gap-1.5 transition-colors ${
            activeTab === 'reinforce'
              ? 'text-sky-400 border-b-2 border-sky-400'
              : 'text-slate-400 hover:text-slate-300'
          }`}
        >
          <ArrowDownToLine className="w-3.5 h-3.5" /> Poslat posily
        </button>
        <button
          onClick={() => setActiveTab('withdraw')}
          className={`flex-1 pb-2 text-xs font-semibold flex items-center justify-center gap-1.5 transition-colors ${
            activeTab === 'withdraw'
              ? 'text-sky-400 border-b-2 border-sky-400'
              : 'text-slate-400 hover:text-slate-300'
          }`}
        >
          <ArrowUpFromLine className="w-3.5 h-3.5" /> Stáhnout do rezerv
        </button>
      </div>

      {activeTab === 'reinforce' ? (
        <div className="space-y-3">
          <div>
            <label className="block text-[11px] text-slate-400 mb-1">Třída jednotky z rezerv</label>
            <div className="grid grid-cols-2 gap-2">
              <button
                type="button"
                onClick={() => setDeployType('WARRIOR')}
                className={`p-2 rounded-lg border text-xs font-semibold flex items-center justify-between transition-colors ${
                  deployType === 'WARRIOR'
                    ? 'bg-sky-500/20 border-sky-500 text-white'
                    : 'bg-slate-800 border-slate-700 text-slate-400 hover:text-slate-300'
                }`}
              >
                <span>⚔️ Válečník</span>
                <span className="text-[10px] opacity-80">{reserveWarriors}</span>
              </button>
              <button
                type="button"
                onClick={() => setDeployType('SUPPORT')}
                className={`p-2 rounded-lg border text-xs font-semibold flex items-center justify-between transition-colors ${
                  deployType === 'SUPPORT'
                    ? 'bg-sky-500/20 border-sky-500 text-white'
                    : 'bg-slate-800 border-slate-700 text-slate-400 hover:text-slate-300'
                }`}
              >
                <span>📡 Support</span>
                <span className="text-[10px] opacity-80">{reserveSupports}</span>
              </button>
            </div>
          </div>

          <div>
            <div className="flex justify-between items-center text-[11px] text-slate-400 mb-1">
              <span>Počet vojáků</span>
              <span>Dostupno: {availableInReserve}</span>
            </div>
            <input
              type="number"
              min="1"
              max={availableInReserve}
              value={deployCount}
              onChange={(e) => setDeployCount(Math.max(1, Math.min(availableInReserve, parseInt(e.target.value) || 0)))}
              className="w-full bg-slate-800 border border-slate-700 rounded-lg px-3 py-2 text-sm text-white focus:outline-none focus:border-sky-500"
            />
          </div>

          {/* Outpost transmission choices */}
          {isOutpost && (
            <div className="p-2.5 bg-slate-800/80 rounded-lg border border-slate-700 text-xs">
              <div className="font-semibold text-slate-200 mb-1.5 flex items-center gap-1">
                <span>Dálkový přesun na Outpost</span>
              </div>
              <label className="flex items-start gap-2 cursor-pointer text-slate-300 mb-1">
                <input
                  type="checkbox"
                  checked={sacrificeSupport}
                  onChange={(e) => setSacrificeSupport(e.target.checked)}
                  className="mt-0.5 rounded border-slate-700 text-sky-500 focus:ring-0 bg-slate-900"
                />
                <span>Obětovat 1 Support z rezerv pro beztrátový přenos (100 % vojáků dorazí).</span>
              </label>
              {!sacrificeSupport && (
                <p className="text-[11px] text-amber-400 mt-1">
                  Bez Support jednotky padne 20 % vojáků při tranzitu přes nepřátelské území.
                </p>
              )}
            </div>
          )}

          <button
            onClick={handleSendReinforcements}
            disabled={availableInReserve < deployCount || deployCount <= 0}
            className="w-full py-2.5 bg-sky-500 hover:bg-sky-400 disabled:opacity-50 disabled:cursor-not-allowed text-slate-950 font-bold text-xs rounded-lg transition-colors flex items-center justify-center gap-1.5"
          >
            <Send className="w-3.5 h-3.5" /> Odeslat posily
          </button>
        </div>
      ) : (
        <div className="space-y-3">
          <div>
            <label className="block text-[11px] text-slate-400 mb-1">Třída jednotky z posádky</label>
            <div className="grid grid-cols-2 gap-2">
              <button
                type="button"
                onClick={() => setWithdrawType('WARRIOR')}
                className={`p-2 rounded-lg border text-xs font-semibold flex items-center justify-between transition-colors ${
                  withdrawType === 'WARRIOR'
                    ? 'bg-sky-500/20 border-sky-500 text-white'
                    : 'bg-slate-800 border-slate-700 text-slate-400 hover:text-slate-300'
                }`}
              >
                <span>⚔️ Válečník</span>
                <span className="text-[10px] opacity-80">{garrisonWarriors}</span>
              </button>
              <button
                type="button"
                onClick={() => setWithdrawType('SUPPORT')}
                className={`p-2 rounded-lg border text-xs font-semibold flex items-center justify-between transition-colors ${
                  withdrawType === 'SUPPORT'
                    ? 'bg-sky-500/20 border-sky-500 text-white'
                    : 'bg-slate-800 border-slate-700 text-slate-400 hover:text-slate-300'
                }`}
              >
                <span>📡 Support</span>
                <span className="text-[10px] opacity-80">{garrisonSupports}</span>
              </button>
            </div>
          </div>

          <div>
            <div className="flex justify-between items-center text-[11px] text-slate-400 mb-1">
              <span>Počet vojáků ke stažení</span>
              <span>V posádce: {availableInGarrison}</span>
            </div>
            <input
              type="number"
              min="1"
              max={availableInGarrison}
              value={withdrawCount}
              onChange={(e) => setWithdrawCount(Math.max(1, Math.min(availableInGarrison, parseInt(e.target.value) || 0)))}
              className="w-full bg-slate-800 border border-slate-700 rounded-lg px-3 py-2 text-sm text-white focus:outline-none focus:border-sky-500"
            />
          </div>

          <button
            onClick={handleWithdrawGarrison}
            disabled={availableInGarrison < withdrawCount || withdrawCount <= 0}
            className="w-full py-2.5 bg-slate-700 hover:bg-slate-600 disabled:opacity-50 disabled:cursor-not-allowed text-white font-bold text-xs rounded-lg transition-colors flex items-center justify-center gap-1.5"
          >
            <ArrowUpFromLine className="w-3.5 h-3.5" /> Stáhnout do rezerv
          </button>
        </div>
      )}
    </div>
  );
};
