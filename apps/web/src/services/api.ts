const API_BASE = '/api/v1';

export class ApiService {
  private static token: string | null = localStorage.getItem('terrango_token');

  static setToken(token: string | null) {
    this.token = token;
    if (token) {
      localStorage.setItem('terrango_token', token);
    } else {
      localStorage.removeItem('terrango_token');
    }
  }

  static getToken(): string | null {
    return this.token;
  }

  private static getHeaders(): HeadersInit {
    const headers: HeadersInit = {
      'Content-Type': 'application/json',
    };
    if (this.token) {
      headers['Authorization'] = `Bearer ${this.token}`;
    }
    return headers;
  }

  static async register(nickname: string, idToken: string) {
    const res = await fetch(`${API_BASE}/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ nickname, idToken }),
    });
    if (!res.ok) {
      const err = await res.json().catch(() => ({}));
      throw new Error(err.message ?? 'Registrace / přihlášení selhalo');
    }
    const data = await res.json();
    this.setToken(data.token);
    return data;
  }

  static async getHexDetail(h3Index: string) {
    const res = await fetch(`${API_BASE}/hex/${h3Index}`, {
      headers: this.getHeaders(),
    });
    if (!res.ok) throw new Error('Nepodařilo se načíst detail hexu');
    return res.json();
  }

  static async getTerritoryList() {
    const res = await fetch(`${API_BASE}/territory/list`, {
      headers: this.getHeaders(),
    });
    if (!res.ok) throw new Error('Nepodařilo se načíst teritoria');
    return res.json();
  }

  static async getBarracks() {
    const res = await fetch(`${API_BASE}/barracks`, {
      headers: this.getHeaders(),
    });
    if (!res.ok) throw new Error('Nepodařilo se načíst kasárna');
    return res.json();
  }

  static async changeCenter(territoryId: string, h3Index: string) {
    const res = await fetch(`${API_BASE}/territory/${territoryId}/center`, {
      method: 'PATCH',
      headers: this.getHeaders(),
      body: JSON.stringify({ h3Index }),
    });
    if (!res.ok) throw new Error('Nepodařilo se změnit centrum');
    return res.json();
  }

  static async renameTerritory(territoryId: string, name: string) {
    const res = await fetch(`${API_BASE}/territory/${territoryId}/rename`, {
      method: 'PATCH',
      headers: this.getHeaders(),
      body: JSON.stringify({ name }),
    });
    if (!res.ok) throw new Error('Nepodařilo se přejmenovat teritorium');
    return res.json();
  }
}
