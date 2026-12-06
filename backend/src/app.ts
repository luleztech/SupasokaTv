import { randomBytes } from 'node:crypto';
import cors from 'cors';
import express from 'express';
import helmet from 'helmet';
import pinoHttp from 'pino-http';
import { env } from './config/env';
import { logger } from './lib/logger';
import { errorHandler } from './middleware/errorHandler';
import { notFound } from './middleware/notFound';
import { apiRouter } from './routes';

export function createApp(): express.Application {
  const app = express();

  app.disable('x-powered-by');
  app.use(helmet());
  app.use(
    cors({
      credentials: true,
      origin: (origin, callback) => {
        // Non-browser or same-origin requests.
        if (!origin) {
          callback(null, true);
          return;
        }
        // Always allow local SupaAdmin web dev origins.
        if (origin.startsWith('http://localhost:') || origin.startsWith('http://127.0.0.1:')) {
          callback(null, true);
          return;
        }
        if (env.corsOrigin === '*') {
          callback(null, true);
          return;
        }
        const allowed = Array.isArray(env.corsOrigin) ? env.corsOrigin : [env.corsOrigin];
        callback(null, allowed.includes(origin));
      },
    }),
  );
  app.use(
    '/api/v1/public/sonicpesa/webhook',
    express.raw({ type: () => true, limit: '1mb' }),
    (req, _res, next) => {
      const buf = req.body;
      if (Buffer.isBuffer(buf)) {
        const raw = buf.toString('utf8');
        (req as express.Request & { rawBody?: string }).rawBody = raw;
        try {
          req.body = raw.length ? JSON.parse(raw) : {};
        } catch {
          req.body = {};
        }
      }
      next();
    },
  );
  // Widevine license POSTs are opaque binary — must not go through express.json().
  app.use(
    '/api/v1/public/relay/license',
    express.raw({ type: () => true, limit: '2mb' }),
  );
  app.use(
    express.json({
      limit: '5mb',
      // Webhook signatures are computed over the exact bytes the gateway sent.
      // Re-serialising the parsed body changes spacing/key order and never matches.
      verify: (req, _res, buf) => {
        const url = (req as express.Request).originalUrl ?? req.url ?? '';
        if (url.includes('/webhook')) {
          (req as express.Request & { rawBody?: string }).rawBody = buf.toString('utf8');
        }
      },
    }),
  );
  app.use(
    pinoHttp({
      logger,
      autoLogging: env.isProd ? { ignore: (req) => req.url === '/api/v1/health' } : true,
    }),
  );

  app.get('/', (_req, res) => {
    res.json({
      ok: true,
      name: 'supasoka-api',
      docs: '/api/v1/health',
    });
  });

  app.get('/account-deletion', (_req, res) => {
    const nonce = randomBytes(16).toString('base64');
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader(
      'Content-Security-Policy',
      `default-src 'none'; script-src 'nonce-${nonce}'; connect-src 'self'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'`,
    );
    res.type('html').send(`<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Supasoka account deletion</title>
  <style>
    body{font:16px/1.5 system-ui,sans-serif;max-width:42rem;margin:3rem auto;padding:0 1rem;color:#172033}
    label{display:block;margin:1rem 0 .25rem}input,button{box-sizing:border-box;font:inherit;padding:.7rem;width:100%}
    button{margin-top:1rem;background:#155eef;color:white;border:0;border-radius:.4rem}
    #status{margin-top:1rem}
  </style>
</head>
<body>
  <main>
    <h1>Request Supasoka account deletion</h1>
    <p>Use this form to request deletion without opening the app. Enter your Supasoka user ID from your profile and, if available, the phone number associated with the account so support can verify the request.</p>
    <form id="request">
      <label for="userId">Supasoka user ID</label>
      <input id="userId" name="userId" required autocomplete="off" placeholder="User-xxxxx">
      <label for="phone">Account phone number</label>
      <input id="phone" name="phone" autocomplete="tel">
      <button type="submit">Continue to deletion support</button>
    </form>
    <p id="status" role="status">Loading Supasoka support contact…</p>
    <h2>What is deleted</h2>
    <p>After the request is verified and completed, Supasoka deletes the account profile, device binding, and associated pending payment-intent records from its backend. Supasoka does not retain those account records after deletion. Payment providers may retain transaction records separately where required by their own legal or regulatory obligations.</p>
    <p>You can also delete your account in the app under Profile → Futa Akaunti.</p>
  </main>
  <script nonce="${nonce}">
    const form = document.getElementById('request');
    const status = document.getElementById('status');
    let supportNumber = '';
    fetch('/api/v1/public/config', {headers: {Accept: 'application/json'}})
      .then(response => {
        if (!response.ok) throw new Error('Support contact unavailable');
        return response.json();
      })
      .then(config => {
        supportNumber = String(config.customerCareWhatsapp || '').replace(/\\D/g, '');
        if (supportNumber.length < 8 || supportNumber.length > 15 || supportNumber === '212600000000') {
          throw new Error('Support contact unavailable');
        }
        status.textContent = 'Your request will be sent to Supasoka support in WhatsApp.';
      })
      .catch(() => {
        status.textContent = 'Supasoka support contact is temporarily unavailable. Please try again later.';
        form.querySelector('button').disabled = true;
      });
    form.addEventListener('submit', event => {
      event.preventDefault();
      if (!supportNumber) return;
      const userId = document.getElementById('userId').value.trim();
      const phone = document.getElementById('phone').value.trim();
      const message = 'I request deletion of my Supasoka account and associated data. User ID: '
        + userId + (phone ? '. Account phone: ' + phone : '');
      window.location.href = 'https://wa.me/' + supportNumber + '?text=' + encodeURIComponent(message);
    });
  </script>
  <noscript><p>JavaScript must be enabled to submit a deletion request through this page.</p></noscript>
</body>
</html>`);
  });

  app.use('/api', apiRouter);

  app.use(notFound);
  app.use(errorHandler);

  return app;
}
