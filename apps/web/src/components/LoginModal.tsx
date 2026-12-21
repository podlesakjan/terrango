import React, { useState } from 'react';
import { ApiService } from '../services/api';

interface LoginModalProps {
  onSuccess: (token: string, nickname: string) => void;
}

export const LoginModal: React.FC<LoginModalProps> = ({ onSuccess }) => {
  const [nickname, setNickname] = useState('');
  const [idToken, setIdToken] = useState('dev-token-' + Math.floor(Math.random() * 1000));
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!nickname.trim()) return;

    setLoading(true);
    setError(null);
    try {
      const res = await ApiService.register(nickname.trim(), idToken.trim());
      onSuccess(res.token, nickname.trim());
    } catch (err: unknown) {
      setError(err instanceof Error ? err.message : 'Chyba přihlášení');
    } finally {
      setLoading(false);
    }
  };

  return (
    <div className="fixed inset-0 bg-black/80 backdrop-blur-sm flex items-center justify-center p-4 z-50">
      <div className="bg-slate-900 border border-slate-800 rounded-2xl max-w-md w-full p-6 shadow-2xl">
        <div className="text-center mb-6">
          <h2 className="text-2xl font-black tracking-wider text-sky-400 uppercase">Terrango</h2>
          <p className="text-sm text-slate-400 mt-1">Strategické operační velitelství</p>
        </div>

        {error && (
          <div className="mb-4 p-3 bg-red-950/60 border border-red-800 rounded-lg text-xs text-red-300">
            {error}
          </div>
        )}

        <form onSubmit={handleSubmit} className="space-y-4">
          <div>
            <label className="block text-xs font-semibold uppercase text-slate-400 mb-1">
              Přezdívka velitele
            </label>
            <input
              type="text"
              required
              value={nickname}
              onChange={(e) => setNickname(e.target.value)}
              placeholder="např. GeneralJan"
              className="w-full bg-slate-950 border border-slate-800 rounded-lg px-3 py-2 text-white placeholder-slate-600 focus:outline-none focus:border-sky-500 text-sm"
            />
          </div>

          <div>
            <label className="block text-xs font-semibold uppercase text-slate-400 mb-1">
              ID Token / Provider Key
            </label>
            <input
              type="text"
              value={idToken}
              onChange={(e) => setIdToken(e.target.value)}
              className="w-full bg-slate-950 border border-slate-800 rounded-lg px-3 py-2 text-slate-400 font-mono text-xs focus:outline-none focus:border-sky-500"
            />
          </div>

          <button
            type="submit"
            disabled={loading}
            className="w-full bg-sky-600 hover:bg-sky-500 disabled:bg-slate-800 text-white font-semibold py-2.5 rounded-lg transition text-sm shadow-lg shadow-sky-600/20"
          >
            {loading ? 'Povolování přístupu...' : 'Vstoupit do centrály'}
          </button>
        </form>
      </div>
    </div>
  );
};
