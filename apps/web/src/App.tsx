import { useEffect, useState, useCallback } from 'react';
import { ApiService } from './services/api';
import { socketService } from './services/socket';
import { TacticalMap } from './components/TacticalMap';
import { HexContextPanel } from './components/HexContextPanel';
import { LoginModal } from './components/LoginModal';
import { AttackAlertBanner } from './components/AttackAlertBanner';
import { HexDetail, MapHexagonView, IncomingAttackAlert } from './types/game';
import { Shield, MapPin } from 'lucide-react';

export function App() {
  const [token, setToken] = useState<string | null>(ApiService.getToken());
  const [hexagons, setHexagons] = useState<Map<string, MapHexagonView>>(new Map());
  const [selectedHex, setSelectedHex] = useState<string | null>(null);
  const [hexDetail, setHexDetail] = useState<HexDetail | null>(null);
  const [alerts, setAlerts] = useState<IncomingAttackAlert[]>([]);
  const [subscribedIndexes, setSubscribedIndexes] = useState<string[]>([]);

  // Connect socket when token is ready
  useEffect(() => {
    if (!token) return;

    const socket = socketService.connect(token);

    socket.on('map_snapshot', (payload: { hexagons: MapHexagonView[] }) => {
      setHexagons((prev) => {
        const next = new Map(prev);
        payload.hexagons.forEach((hex) => next.set(hex.h3Index, hex));
        return next;
      });
    });

    socket.on('map_grid_update', (payload: { hexagons: MapHexagonView[] }) => {
      setHexagons((prev) => {
        const next = new Map(prev);
        payload.hexagons.forEach((hex) => next.set(hex.h3Index, hex));
        return next;
      });
    });

    socket.on('incoming_attack_alert', (payload: IncomingAttackAlert) => {
      setAlerts((prev) => [payload, ...prev]);
    });

    socket.on('hex_detail_update', (payload: HexDetail) => {
      if (payload.h3Index === selectedHex) {
        setHexDetail(payload);
      }
    });

    return () => {
      socket.off('map_snapshot');
      socket.off('map_grid_update');
      socket.off('incoming_attack_alert');
      socket.off('hex_detail_update');
    };
  }, [token, selectedHex]);

  // Request new bounds from socket
  const handleBoundsChanged = useCallback((visibleIndexes: string[]) => {
    setSubscribedIndexes(visibleIndexes);
    socketService.subscribeMap(visibleIndexes);
  }, []);

  const handleSelectHex = async (h3Index: string) => {
    setSelectedHex(h3Index);
    try {
      const detail = await ApiService.getHexDetail(h3Index);
      setHexDetail(detail);
    } catch (e) {
      console.error('Failed to load hex detail:', e);
    }
  };

  const handleLogout = () => {
    ApiService.setToken(null);
    socketService.disconnect();
    setToken(null);
    setSelectedHex(null);
    setHexDetail(null);
  };

  if (!token) {
    return <LoginModal onSuccess={(newToken) => setToken(newToken)} />;
  }

  return (
    <div className="relative w-screen h-screen flex flex-col bg-game-dark">
      {/* Top Bar */}
      <header className="h-14 bg-slate-900/90 backdrop-blur-md border-b border-slate-800 px-6 flex items-center justify-between z-30 shrink-0">
        <div className="flex items-center gap-3">
          <div className="p-1.5 bg-sky-500/10 rounded-lg border border-sky-500/20">
            <Shield className="w-5 h-5 text-sky-400" />
          </div>
          <div>
            <h1 className="text-sm font-black uppercase tracking-wider text-white">Terrango</h1>
            <p className="text-[10px] text-slate-400 font-mono">Strategická centrála velení</p>
          </div>
        </div>

        <div className="flex items-center gap-4">
          <div className="flex items-center gap-2 text-xs text-slate-400 bg-slate-800/80 px-3 py-1.5 rounded-lg border border-slate-700">
            <MapPin className="w-3.5 h-3.5 text-sky-400" />
            <span>Sledováno: {subscribedIndexes.length} sektorů</span>
          </div>

          <button
            onClick={handleLogout}
            className="text-xs text-slate-400 hover:text-white px-2 py-1 rounded border border-transparent hover:border-slate-700 transition"
          >
            Odhlásit
          </button>
        </div>
      </header>

      {/* Main Tactical Screen */}
      <main className="relative flex-1 w-full h-full overflow-hidden">
        <TacticalMap
          hexagons={hexagons}
          selectedHexIndex={selectedHex}
          onSelectHex={handleSelectHex}
          onBoundsChanged={handleBoundsChanged}
        />

        <AttackAlertBanner
          alerts={alerts}
          onFocusHex={handleSelectHex}
          onDismiss={(idx) => setAlerts((prev) => prev.filter((_, i) => i !== idx))}
        />

        <HexContextPanel detail={hexDetail} onClose={() => setSelectedHex(null)} />
      </main>
    </div>
  );
}
