import React, { useState } from 'react';
import { HexDetail, HexDetailOwnedPayload, SoldierType } from '../types/game';
import { socketService } from '../services/socket';
import { Shield, Send, Users, AlertTriangle, Crown, ArrowDownToLine, ArrowUpFromLine } from 'lucide-react';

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
    return (
      <div className="absolute right-4 top-20 w-80 bg-slate-900/95 backdrop-blur-md border border-red-500/40 rounded-xl p-4 shadow-2xl z-20">
        <div className="flex justify-between items-center mb-3">
          <span className="text-xs uppercase font-bold text-red-400">Nepřátelské území</span>
          <button onClick={onClose} className="text-slate-400 hover:text-white">✕</button>
        </div>
        <h3 className="text-lg font-bold text-white mb-1">{detail.ownerName}</h3>
        <p className="text-xs font-mono text-slate-400 break-all mb-3">{detail.h3Index}</p>
        <div className="bg-red-950/40 border border-red-800/50 p-3 rounded-lg mb-4 text-xs text-red-200">
          Mlha války: <span className="font-semibold">{detail.fogOfWar}</span>
        </div>
        <div className="p-3 bg-slate-800/80 rounded-lg text-xs text-amber-400 flex items-start gap-2">
          <AlertTriangle className="w-4 h-4 shrink-0 mt-0.5" />
          <span>Útok ani špionáž nelze provést z webu. Musíte přijít osobně s mobilní aplikací.</span>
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
          <div className="text-[10px] text-slate-400 mt-0.5">
            ⚔️ {garrisonWarriors} • 📡 {garrisonSupports}
          </div>
        </div>

        <div className="bg-slate-800/80 p-2.5 rounded-lg border border-slate-700">
          <div className="text-[10px] text-slate-400 uppercase flex items-center gap-1">
            <Shield className="w-3 h-3 text-emerald-400" /> Bonus obrany
          </div>
          <div className="text-lg font-bold text-emerald-400 mt-0.5">
            +{owned.backgroundBonusPercent}%
          </div>
          <div className="text-[10px] text-slate-400 mt-0.5">
            Rezervy: ⚔️ {reserveWarriors} • 📡 {reserveSupports}
          </div>
        </div>
      </div>

      {/* Tabs: Posily (Deploy) / Stáhnout (Withdraw) */}
      <div className="flex rounded-lg bg-slate-800/80 p-1 mb-3 border border-slate-700">
        <button
          onClick={() => setActiveTab('reinforce')}
          className={`flex-1 py-1 px-2 text-xs font-semibold rounded-md transition flex items-center justify-center gap-1 ${
            activeTab === 'reinforce'
              ? 'bg-sky-600 text-white shadow'
              : 'text-slate-400 hover:text-white'
          }`}
        >
          <ArrowDownToLine className="w-3.5 h-3.5" />
          Poslat posily
        </button>
        <button
          onClick={() => setActiveTab('withdraw')}
          className={`flex-1 py-1 px-2 text-xs font-semibold rounded-md transition flex items-center justify-center gap-1 ${
            activeTab === 'withdraw'
              ? 'bg-amber-600 text-white shadow'
              : 'text-slate-400 hover:text-white'
          }`}
        >
          <ArrowUpFromLine className="w-3.5 h-3.5" />
          Stáhnout do rezerv
        </button>
      </div>

      {/* Tab Content */}
      {activeTab === 'reinforce' ? (
        <div className="bg-slate-800/60 p-3 rounded-lg border border-slate-700">
          <div className="flex items-center justify-between text-xs text-slate-300 mb-2">
            <span>Dostupné rezervy:</span>
            <div className="flex gap-2">
              <button
                type="button"
                onClick={() => {
                  setDeployType('WARRIOR');
                  setDeployCount(1);
                }}
                className={`px-1.5 py-0.5 rounded text-[11px] font-semibold transition ${
                  deployType === 'WARRIOR' ? 'bg-sky-500/20 text-sky-300 border border-sky-500/40' : 'text-slate-400 hover:text-white'
                }`}
              >
                ⚔️ {reserveWarriors}
              </button>
              <button
                type="button"
                onClick={() => {
                  setDeployType('SUPPORT');
                  setDeployCount(1);
                }}
                className={`px-1.5 py-0.5 rounded text-[11px] font-semibold transition ${
                  deployType === 'SUPPORT' ? 'bg-sky-500/20 text-sky-300 border border-sky-500/40' : 'text-slate-400 hover:text-white'
                }`}
              >
                📡 {reserveSupports}
              </button>
            </div>
          </div>

          <div className="flex items-center gap-2 mb-3">
            <input
              type="number"
              min={1}
              max={Math.max(1, availableInReserve)}
              value={deployCount}
              onChange={(e) => setDeployCount(Math.max(1, Math.min(availableInReserve || 1, parseInt(e.target.value) || 1)))}
              className="w-20 bg-slate-900 border border-slate-700 rounded px-2 py-1 text-sm text-white focus:outline-none focus:border-sky-500"
            />
            <button
              onClick={handleSendReinforcements}
              disabled={availableInReserve === 0}
              className="flex-1 bg-sky-600 hover:bg-sky-500 disabled:bg-slate-700 disabled:text-slate-500 text-white text-xs font-semibold py-1.5 px-3 rounded transition flex items-center justify-center gap-1"
            >
              <Send className="w-3.5 h-3.5" />
              Odeslat {deployType === 'WARRIOR' ? 'Válečníky' : 'Support'}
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
              <span>Obětovat 1x Support (jinak 20% ztráta při přenosu)</span>
            </label>
          )}
        </div>
      ) : (
        <div className="bg-slate-800/60 p-3 rounded-lg border border-slate-700">
          <div className="flex items-center justify-between text-xs text-slate-300 mb-2">
            <span>Jednotky v posádce:</span>
            <div className="flex gap-2">
              <button
                type="button"
                onClick={() => {
                  setWithdrawType('WARRIOR');
                  setWithdrawCount(1);
                }}
                className={`px-1.5 py-0.5 rounded text-[11px] font-semibold transition ${
                  withdrawType === 'WARRIOR' ? 'bg-amber-500/20 text-amber-300 border border-amber-500/40' : 'text-slate-400 hover:text-white'
                }`}
              >
                ⚔️ {garrisonWarriors}
              </button>
              <button
                type="button"
                onClick={() => {
                  setWithdrawType('SUPPORT');
                  setWithdrawCount(1);
                }}
                className={`px-1.5 py-0.5 rounded text-[11px] font-semibold transition ${
                  withdrawType === 'SUPPORT' ? 'bg-amber-500/20 text-amber-300 border border-amber-500/40' : 'text-slate-400 hover:text-white'
                }`}
              >
                📡 {garrisonSupports}
              </button>
            </div>
          </div>

          <div className="flex items-center gap-2">
            <input
              type="number"
              min={1}
              max={Math.max(1, availableInGarrison)}
              value={withdrawCount}
              onChange={(e) => setWithdrawCount(Math.max(1, Math.min(availableInGarrison || 1, parseInt(e.target.value) || 1)))}
              className="w-20 bg-slate-900 border border-slate-700 rounded px-2 py-1 text-sm text-white focus:outline-none focus:border-amber-500"
            />
            <button
              onClick={handleWithdrawGarrison}
              disabled={availableInGarrison === 0}
              className="flex-1 bg-amber-600 hover:bg-amber-500 disabled:bg-slate-700 disabled:text-slate-500 text-white text-xs font-semibold py-1.5 px-3 rounded transition flex items-center justify-center gap-1"
            >
              <ArrowUpFromLine className="w-3.5 h-3.5" />
              Stáhnout do rezerv
            </button>
          </div>
        </div>
      )}
    </div>
  );
};
