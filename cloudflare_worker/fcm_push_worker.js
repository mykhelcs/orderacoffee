/**
 * Free Spark-Compatible Closed-App FCM Push Relay (Cloudflare Worker)
 *
 * Keeps your Firebase Service Account private key strictly in Cloudflare Worker Secrets
 * (`wrangler secret put FIREBASE_SERVICE_ACCOUNT_JSON`) — NEVER inside the Flutter app or `.env`.
 *
 * Required Worker Secrets:
 *   - FIREBASE_SERVICE_ACCOUNT_JSON : full Firebase service account JSON string
 *   - RELAY_BEARER_TOKEN            : optional shared secret matching FCM_PUSH_WEBHOOK_TOKEN
 *
 * Flutter run/build define:
 *   --dart-define=FCM_PUSH_WEBHOOK_URL=https://cafego-fcm-relay.<subdomain>.workers.dev
 *   --dart-define=FCM_PUSH_WEBHOOK_TOKEN=<matching-token>
 */

function base64UrlEncode(input) {
  const bytes = typeof input === 'string' ? new TextEncoder().encode(input) : new Uint8Array(input);
  let binary = '';
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

async function importPrivateKey(pem) {
  const clean = pem
    .replace('-----BEGIN PRIVATE KEY-----', '')
    .replace('-----END PRIVATE KEY-----', '')
    .replace(/\s+/g, '');
  const binary = Uint8Array.from(atob(clean), (c) => c.charCodeAt(0));
  return crypto.subtle.importKey(
    'pkcs8',
    binary.buffer,
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign']
  );
}

async function getGoogleAccessToken(sa) {
  const now = Math.floor(Date.now() / 1000);
  const header = base64UrlEncode(JSON.stringify({ alg: 'RS256', typ: 'JWT' }));
  const claim = base64UrlEncode(
    JSON.stringify({
      iss: sa.client_email,
      scope: 'https://www.googleapis.com/auth/firebase.messaging https://www.googleapis.com/auth/datastore',
      aud: 'https://oauth2.googleapis.com/token',
      iat: now,
      exp: now + 3600,
    })
  );
  const unsigned = `${header}.${claim}`;
  const key = await importPrivateKey(sa.private_key);
  const sig = await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, new TextEncoder().encode(unsigned));
  const jwt = `${unsigned}.${base64UrlEncode(sig)}`;

  const res = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: `grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer&assertion=${jwt}`,
  });
  const data = await res.json();
  if (!data.access_token) throw new Error(`OAuth error: ${JSON.stringify(data)}`);
  return data.access_token;
}

async function resolveTargetFcmTokens(projectId, accessToken, payload) {
  const { recipientId, recipientRole } = payload;
  if (recipientId) {
    const res = await fetch(
      `https://firestore.googleapis.com/v1/projects/${projectId}/databases/(default)/documents/users/${recipientId}`,
      { headers: { Authorization: `Bearer ${accessToken}` } }
    );
    if (!res.ok) return [];
    const doc = await res.json();
    const token = doc?.fields?.fcmToken?.stringValue;
    return token ? [token] : [];
  }

  if (recipientRole === 'staff' || recipientRole === 'admin') {
    const queryRes = await fetch(
      `https://firestore.googleapis.com/v1/projects/${projectId}/databases/(default)/documents:runQuery`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${accessToken}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          structuredQuery: {
            from: [{ collectionId: 'users' }],
            where: {
              fieldFilter: {
                field: { fieldPath: 'role' },
                op: 'EQUAL',
                value: { stringValue: recipientRole },
              },
            },
          },
        }),
      }
    );
    if (!queryRes.ok) return [];
    const rows = await queryRes.json();
    return rows
      .map((r) => r?.document?.fields?.fcmToken?.stringValue)
      .filter((t) => typeof t === 'string' && t.length > 0);
  }
  return [];
}

export default {
  async fetch(request, env) {
    if (request.method !== 'POST') {
      return new Response('Method not allowed', { status: 405 });
    }
    if (env.RELAY_BEARER_TOKEN) {
      const auth = request.headers.get('Authorization') || '';
      if (auth !== `Bearer ${env.RELAY_BEARER_TOKEN}`) {
        return new Response('Unauthorized', { status: 401 });
      }
    }

    const payload = await request.json();
    const sa = JSON.parse(env.FIREBASE_SERVICE_ACCOUNT_JSON);
    const accessToken = await getGoogleAccessToken(sa);
    const tokens = [...new Set(await resolveTargetFcmTokens(sa.project_id, accessToken, payload))];

    const results = [];
    for (const token of tokens) {
      const fcmRes = await fetch(
        `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`,
        {
          method: 'POST',
          headers: {
            Authorization: `Bearer ${accessToken}`,
            'Content-Type': 'application/json',
          },
          body: JSON.stringify({
            message: {
              token,
              notification: {
                title: payload.title || 'CafeGO Update',
                body: payload.message || '',
              },
              data: {
                orderId: String(payload.orderId || ''),
                type: String(payload.type || ''),
                notificationId: String(payload.notificationId || ''),
              },
            },
          }),
        }
      );
      results.push({ status: fcmRes.status });
    }

    return new Response(JSON.stringify({ sent: results.length, results }), {
      headers: { 'Content-Type': 'application/json' },
    });
  },
};
