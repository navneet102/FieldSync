'use strict';

const express = require('express');
const cors = require('cors');
const { withTransaction, pool } = require('./db');
const { processPushBatch, pullChanges } = require('./syncService');

function createApp(deps = {}) {
  const app = express();
  app.use(cors());
  app.use(express.json({ limit: '5mb' }));

  const runInTx = deps.withTransaction || withTransaction;
  const queryDb = deps.query || ((text, params) => pool.query(text, params));

  function extractIdentity(req) {
    const userId = (req.header('X-User-Id') || 'user_a').trim();
    const teamId = (req.header('X-Team-Id') || 'team_1').trim();
    return { userId, teamId };
  }

  app.get('/health', async (_req, res) => {
    try {
      await queryDb('SELECT 1');
      res.json({ status: 'ok', service: 'fieldsync-backend', db: 'connected' });
    } catch (err) {
      res.status(503).json({
        status: 'degraded',
        service: 'fieldsync-backend',
        db: 'disconnected',
        error: err.message,
      });
    }
  });

  app.post('/sync/push', async (req, res) => {
    const { userId, teamId } = extractIdentity(req);
    const ops = req.body?.ops;

    if (!Array.isArray(ops)) {
      return res.status(400).json({
        error: 'Request body must include an "ops" array.',
      });
    }

    try {
      const results = await runInTx((client) =>
        processPushBatch(client, { teamId, userId, ops })
      );
      res.json({ results });
    } catch (err) {
      console.error('[POST /sync/push] error:', err);
      res.status(500).json({ error: err.message || 'Internal server error' });
    }
  });

  app.get('/sync/pull', async (req, res) => {
    const { teamId } = extractIdentity(req);
    const rawCursor = req.query.cursor ?? '0';
    const cursor = Number(rawCursor);

    if (!Number.isFinite(cursor) || cursor < 0) {
      return res.status(400).json({ error: 'Invalid cursor parameter.' });
    }

    try {
      const payload = await runInTx((client) =>
        pullChanges(client, { teamId, cursor })
      );
      res.json(payload);
    } catch (err) {
      console.error('[GET /sync/pull] error:', err);
      res.status(500).json({ error: err.message || 'Internal server error' });
    }
  });

  return app;
}

module.exports = { createApp };
