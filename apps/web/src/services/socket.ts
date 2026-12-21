import { io, Socket } from 'socket.io-client';

class SocketService {
  private socket: Socket | null = null;

  connect(token: string): Socket {
    if (this.socket?.connected) {
      return this.socket;
    }

    this.socket = io({
      auth: { token },
      extraHeaders: {
        Authorization: `Bearer ${token}`,
      },
      reconnectionAttempts: 5,
      reconnectionDelay: 2000,
    });

    return this.socket;
  }

  getSocket(): Socket | null {
    return this.socket;
  }

  disconnect() {
    if (this.socket) {
      this.socket.disconnect();
      this.socket = null;
    }
  }

  requestMapSnapshot(visibleH3Indexes: string[]) {
    this.socket?.emit('request_map_snapshot', { visibleH3Indexes });
  }

  subscribeMap(visibleH3Indexes: string[]) {
    this.socket?.emit('map_subscribe', { visibleH3Indexes });
  }

  sendReinforcements(
    targetH3Index: string,
    composition: Array<{ type: string; count: number; totalBs?: number }>,
    burnSupportCount: number | null,
  ) {
    this.socket?.emit('send_reinforcements', {
      targetH3Index,
      composition,
      burnSupportCount,
    });
  }

  modifyGarrison(
    h3Index: string,
    action: 'DEPLOY' | 'WITHDRAW',
    composition: Array<{ type: string; count: number; totalBs?: number }>,
  ) {
    this.socket?.emit('garrison_modify', {
      h3Index,
      action,
      composition,
    });
  }
}

export const socketService = new SocketService();
