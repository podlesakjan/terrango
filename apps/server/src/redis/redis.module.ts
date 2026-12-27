import { Global, Logger, Module, OnModuleDestroy, Provider } from '@nestjs/common';
import Redis from 'ioredis';

export class RedisService implements OnModuleDestroy {
  private readonly logger = new Logger(RedisService.name);
  private publisher: Redis | null = null;
  private subscriber: Redis | null = null;
  private unavailable = false;
  private readonly patternCallbacks = new Map<
    string,
    Set<(channel: string, message: string) => void>
  >();
  private readonly channelCallbacks = new Map<
    string,
    Set<(channel: string, message: string) => void>
  >();

  constructor(redisUrl?: string) {
    const url = redisUrl ?? process.env.REDIS_URL ?? null;
    if (!url) {
      return;
    }

    this.publisher = this.createClient(url);
    this.subscriber = this.createClient(url);

    this.subscriber.on('pmessage', (pattern: string, channel: string, message: string) => {
      const callbacks = this.patternCallbacks.get(pattern);
      if (callbacks) {
        for (const cb of callbacks) {
          try {
            cb(channel, message);
          } catch (err) {
            this.logger.error(`Error in Redis pmessage callback for pattern ${pattern}:`, err);
          }
        }
      }
    });

    this.subscriber.on('message', (channel: string, message: string) => {
      const callbacks = this.channelCallbacks.get(channel);
      if (callbacks) {
        for (const cb of callbacks) {
          try {
            cb(channel, message);
          } catch (err) {
            this.logger.error(`Error in Redis message callback for channel ${channel}:`, err);
          }
        }
      }
    });
  }

  get isEnabled(): boolean {
    return !this.unavailable && this.publisher !== null && this.subscriber !== null;
  }

  private createClient(url: string): Redis {
    const client = new Redis(url, {
      lazyConnect: true,
      maxRetriesPerRequest: 1,
      retryStrategy: () => null,
    });
    client.on('error', () => this.disable());
    return client;
  }

  private disable(): void {
    if (this.unavailable) return;

    this.unavailable = true;
    this.logger.warn('Redis is unavailable; using local in-process game events.');
    this.publisher?.disconnect();
    this.subscriber?.disconnect();
    this.publisher = null;
    this.subscriber = null;
  }

  async publish(channel: string, message: string): Promise<boolean> {
    if (!this.publisher) return false;
    try {
      await this.publisher.publish(channel, message);
      return true;
    } catch {
      this.disable();
      return false;
    }
  }

  async subscribe(
    channel: string,
    callback: (channel: string, message: string) => void,
  ): Promise<boolean> {
    if (!this.subscriber) return false;
    try {
      if (!this.channelCallbacks.has(channel)) {
        this.channelCallbacks.set(channel, new Set());
      }
      this.channelCallbacks.get(channel)!.add(callback);
      await this.subscriber.subscribe(channel);
      return true;
    } catch {
      this.disable();
      return false;
    }
  }

  async pSubscribe(
    pattern: string,
    callback: (channel: string, message: string) => void,
  ): Promise<boolean> {
    if (!this.subscriber) return false;
    try {
      if (!this.patternCallbacks.has(pattern)) {
        this.patternCallbacks.set(pattern, new Set());
      }
      this.patternCallbacks.get(pattern)!.add(callback);
      await this.subscriber.psubscribe(pattern);
      return true;
    } catch {
      this.disable();
      return false;
    }
  }

  onModuleDestroy() {
    this.publisher?.disconnect();
    this.subscriber?.disconnect();
  }
}

const redisProvider: Provider = {
  provide: RedisService,
  useFactory: () => {
    try {
      return new RedisService(process.env.REDIS_URL);
    } catch {
      return new RedisService(undefined);
    }
  },
};

@Global()
@Module({
  providers: [redisProvider],
  exports: [RedisService],
})
export class RedisModule {}
