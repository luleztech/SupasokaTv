import { cert, getApps, initializeApp } from 'firebase-admin/app';
import { getMessaging } from 'firebase-admin/messaging';
import { readFileSync } from 'node:fs';
import { env } from '../config/env';

type ServiceAccountLike = {
  project_id?: string;
  client_email?: string;
  private_key?: string;
};

function tryLoadServiceAccountFromJsonEnv(): ServiceAccountLike | null {
  const raw = env.fcmServiceAccountJson.trim();
  if (!raw) return null;
  try {
    return JSON.parse(raw) as ServiceAccountLike;
  } catch (_) {
    throw new Error('FCM_SERVICE_ACCOUNT_JSON is not valid JSON');
  }
}

function tryLoadServiceAccountFromFile(): ServiceAccountLike | null {
  const path = env.fcmServiceAccountPath.trim();
  if (!path) return null;
  try {
    const raw = readFileSync(path, 'utf-8');
    return JSON.parse(raw) as ServiceAccountLike;
  } catch (_) {
    throw new Error('Could not read/parse FCM_SERVICE_ACCOUNT_PATH json file');
  }
}

function ensureFirebaseApp(): void {
  if (getApps().length > 0) return;
  const fromJsonEnv = tryLoadServiceAccountFromJsonEnv();
  const fromFile = tryLoadServiceAccountFromFile();

  const projectId = (fromJsonEnv?.project_id ?? fromFile?.project_id ?? env.fcmProjectId).trim();
  const clientEmail = (fromJsonEnv?.client_email ?? fromFile?.client_email ?? env.fcmClientEmail).trim();
  const privateKey = (fromJsonEnv?.private_key ?? fromFile?.private_key ?? env.fcmPrivateKey).trim();
  if (!projectId || !clientEmail || !privateKey) {
    throw new Error(
      'FCM credentials missing. Use FCM_SERVICE_ACCOUNT_JSON, FCM_SERVICE_ACCOUNT_PATH, or (FCM_PROJECT_ID / FCM_CLIENT_EMAIL / FCM_PRIVATE_KEY).',
    );
  }
  initializeApp({
    credential: cert({
      projectId,
      clientEmail,
      privateKey,
    }),
  });
}

function topicForTarget(target: string): string {
  const t = target.trim().toLowerCase();
  if (t === 'premium') return 'premium_users';
  if (t === 'free') return 'free_users';
  return 'all_users';
}

function topicForUser(publicId: string): string {
  const clean = publicId.trim().replace(/[^a-zA-Z0-9\-_.~%]/g, '_');
  return `user_${clean}`;
}

/** 28 days — deliver when device comes back online. */
const FCM_TTL_MS = 28 * 24 * 60 * 60 * 1000;

const androidPushConfig = {
  priority: 'high' as const,
  ttl: FCM_TTL_MS,
  notification: {
    channelId: 'supasoka_high_importance',
    defaultSound: true,
    priority: 'high' as const,
    visibility: 'public' as const,
  },
};

export function checkPushConfiguration(): { ok: true } {
  ensureFirebaseApp();
  return { ok: true };
}

export async function sendPushToRawTopic(input: {
  topic: string;
  title: string;
  body: string;
  data?: Record<string, string>;
  ttlMs?: number;
}): Promise<{ topic: string; messageId: string }> {
  ensureFirebaseApp();
  const topic = input.topic.trim().replace(/[^a-zA-Z0-9\-_.~%]/g, '_');
  const title = input.title.trim();
  const body = input.body.trim();
  if (!topic) throw new Error('topic is required');
  if (!title) throw new Error('title is required');

  const messageId = await getMessaging().send({
    topic,
    notification: { title, body },
    data: {
      source: 'supasoka_ratiba',
      ...(input.data ?? {}),
    },
    android: {
      ...androidPushConfig,
      ttl: input.ttlMs ?? 15 * 60 * 1000,
    },
  });
  return { topic, messageId };
}

export async function sendPushToTopic(input: {
  title: string;
  body: string;
  target: string;
}): Promise<{ topic: string; messageId: string }> {
  ensureFirebaseApp();
  const title = input.title.trim();
  const body = input.body.trim();
  if (!title) throw new Error('title is required');
  const topic = topicForTarget(input.target);

  const messageId = await getMessaging().send({
    topic,
    notification: { title, body },
    data: {
      target: input.target.trim() || 'all',
      source: 'supaadmin',
    },
    android: androidPushConfig,
  });
  return { topic, messageId };
}

export async function sendPushToUser(input: {
  publicId: string;
  title: string;
  body: string;
}): Promise<{ topic: string; messageId: string }> {
  ensureFirebaseApp();
  const title = input.title.trim();
  const body = input.body.trim();
  const publicId = input.publicId.trim();
  if (!title) throw new Error('title is required');
  if (!publicId) throw new Error('publicId is required');
  const topic = topicForUser(publicId);

  const messageId = await getMessaging().send({
    topic,
    notification: { title, body },
    data: {
      source: 'supaadmin',
      target: `user:${publicId}`,
    },
    android: androidPushConfig,
  });
  return { topic, messageId };
}

/** Many phones at once. Sending one-by-one was cut off near 80 when the request ran out of time. */
export async function sendPushToMany(input: {
  publicIds: string[];
  title: string;
  body: string;
}): Promise<{ sent: number; failed: number }> {
  ensureFirebaseApp();
  const title = input.title.trim();
  const body = input.body.trim();
  const ids = [...new Set(input.publicIds.map((id) => id.trim()).filter((id) => id.length > 0))];
  if (!title || ids.length === 0) return { sent: 0, failed: 0 };

  async function deliver(list: string[]): Promise<string[]> {
    const queue = [...list];
    const failed: string[] = [];
    const workers = Math.min(25, queue.length);
    await Promise.all(
      Array.from({ length: workers }, async () => {
        while (queue.length > 0) {
          const publicId = queue.shift();
          if (!publicId) return;
          try {
            await sendPushToUser({ publicId, title, body });
          } catch {
            failed.push(publicId);
          }
        }
      }),
    );
    return failed;
  }

  const firstFailures = await deliver(ids);
  const stillFailed = firstFailures.length > 0 ? await deliver(firstFailures) : [];
  return { sent: ids.length - stillFailed.length, failed: stillFailed.length };
}
