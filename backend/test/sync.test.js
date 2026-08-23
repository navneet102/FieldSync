'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { validateStatusTransition, validatePriority } = require('../src/syncLogic');
const { processPushBatch, pullChanges } = require('../src/syncService');
const { createApp } = require('../src/app');

class FakePgClient {
  constructor() {
    this.seq = 0;
    this.incidents = new Map();
    this.comments = new Map();
    this.processedOps = new Map();
    this.locksAcquired = [];
  }

  nextSeq() {
    this.seq += 1;
    return this.seq;
  }

  async query(sql, params = []) {
    const normalized = sql.replace(/\s+/g, ' ').trim();

    if (normalized.startsWith('SELECT pg_advisory_xact_lock')) {
      this.locksAcquired.push(params[0]);
      return { rowCount: 1, rows: [{}] };
    }

    if (normalized.startsWith('SELECT result FROM processed_ops WHERE op_id = $1')) {
      const stored = this.processedOps.get(params[0]);
      return stored
        ? { rowCount: 1, rows: [{ result: stored }] }
        : { rowCount: 0, rows: [] };
    }

    if (normalized.startsWith('INSERT INTO processed_ops')) {
      const [opId, , , resultJson] = params;
      if (!this.processedOps.has(opId)) {
        this.processedOps.set(opId, JSON.parse(resultJson));
      }
      return { rowCount: 1, rows: [] };
    }

    if (normalized.startsWith('INSERT INTO comments')) {
      const [id, incidentId, teamId, author, body, createdAt] = params;
      if (this.comments.has(id)) {
        return { rowCount: 0, rows: [] };
      }
      const seq = this.nextSeq();
      this.comments.set(id, {
        id,
        incident_id: incidentId,
        team_id: teamId,
        author,
        body,
        created_at: createdAt,
        seq,
      });
      return { rowCount: 1, rows: [{ seq }] };
    }

    if (normalized.startsWith('INSERT INTO incidents')) {
      const [id, teamId, title, description, priority, status, assignee, createdAt] = params;
      if (this.incidents.has(id)) {
        return { rowCount: 0, rows: [] };
      }
      const seq = this.nextSeq();
      const row = {
        id,
        team_id: teamId,
        title,
        description,
        priority,
        status,
        assignee,
        is_deleted: false,
        deleted_at: null,
        created_at: createdAt,
        updated_at: createdAt,
        title_ver: 1,
        description_ver: 1,
        priority_ver: 1,
        status_ver: 1,
        assignee_ver: 1,
        delete_ver: 1,
        seq,
      };
      this.incidents.set(id, row);
      return { rowCount: 1, rows: [row] };
    }

    if (normalized.startsWith('SELECT * FROM incidents WHERE id = $1 AND team_id = $2')) {
      const row = this.incidents.get(params[0]);
      if (!row || row.team_id !== params[1]) {
        return { rowCount: 0, rows: [] };
      }
      return { rowCount: 1, rows: [{ ...row }] };
    }

    if (normalized.startsWith('SELECT seq, title_ver')) {
      const row = this.incidents.get(params[0]);
      if (!row || row.team_id !== params[1]) {
        return { rowCount: 0, rows: [] };
      }
      return { rowCount: 1, rows: [{ ...row }] };
    }

    if (normalized.startsWith('UPDATE incidents SET is_deleted = TRUE')) {
      const [newDeleteVer, id, teamId] = params;
      const row = this.incidents.get(id);
      if (!row || row.team_id !== teamId) {
        return { rowCount: 0, rows: [] };
      }
      row.is_deleted = true;
      row.deleted_at = new Date().toISOString();
      row.updated_at = row.deleted_at;
      row.delete_ver = Number(newDeleteVer);
      row.seq = this.nextSeq();
      return { rowCount: 1, rows: [{ seq: row.seq, delete_ver: row.delete_ver }] };
    }

    if (normalized.startsWith('UPDATE incidents SET')) {
      const id = params[params.length - 2];
      const teamId = params[params.length - 1];
      const row = this.incidents.get(id);
      if (!row || row.team_id !== teamId) {
        return { rowCount: 0, rows: [] };
      }

      const setMatch = normalized.match(/SET (.+) WHERE id =/);
      const assignments = setMatch[1].split(',').map((s) => s.trim());
      for (const assignment of assignments) {
        const m = assignment.match(/^(\w+) = \$(\d+)$/);
        if (m) {
          const col = m[1];
          const idx = Number(m[2]) - 1;
          row[col] = params[idx];
        }
      }
      row.updated_at = new Date().toISOString();
      row.seq = this.nextSeq();
      return { rowCount: 1, rows: [{ seq: row.seq }] };
    }

    if (normalized.includes('FROM incidents WHERE team_id = $1 AND seq > $2')) {
      const [teamId, cursor] = params;
      const rows = [...this.incidents.values()]
        .filter((r) => r.team_id === teamId && r.seq > Number(cursor))
        .sort((a, b) => a.seq - b.seq);
      return { rowCount: rows.length, rows };
    }

    if (normalized.includes('FROM comments WHERE team_id = $1 AND seq > $2')) {
      const [teamId, cursor] = params;
      const rows = [...this.comments.values()]
        .filter((r) => r.team_id === teamId && r.seq > Number(cursor))
        .sort((a, b) => a.seq - b.seq);
      return { rowCount: rows.length, rows };
    }

    throw new Error(`Unhandled query in FakePgClient: ${normalized}`);
  }
}

test('validateStatusTransition enforces strict linear workflow', () => {
  assert.equal(validateStatusTransition('open', 'open').valid, true);
  assert.equal(validateStatusTransition('open', 'in_progress').valid, true);
  assert.equal(validateStatusTransition('in_progress', 'resolved').valid, true);
  assert.equal(validateStatusTransition('resolved', 'closed').valid, true);

  assert.equal(validateStatusTransition('open', 'closed').valid, false);
  assert.equal(validateStatusTransition('open', 'resolved').valid, false);
  assert.equal(validateStatusTransition('closed', 'open').valid, false);
  assert.equal(validateStatusTransition('resolved', 'in_progress').valid, false);
});

test('validatePriority rejects invalid priorities', () => {
  assert.equal(validatePriority('critical').valid, true);
  assert.equal(validatePriority('urgent').valid, false);
});

test('push acquires advisory lock, handles create + idempotent retry', async () => {
  const client = new FakePgClient();
  const createOp = {
    op_id: 'op-1',
    entity_type: 'incident',
    entity_id: 'inc-1',
    op_type: 'create',
    changed_fields: {
      title: 'Broken pump',
      description: 'Leaking seal',
      priority: 'high',
      status: 'open',
      assignee: 'user_a',
    },
    base_versions: {},
    created_at: '2026-01-01T10:00:00.000Z',
  };

  const r1 = await processPushBatch(client, {
    teamId: 'team_1',
    userId: 'user_a',
    ops: [createOp],
  });
  assert.deepEqual(client.locksAcquired, ['team_1']);
  assert.equal(r1[0].status, 'applied');
  assert.equal(client.incidents.size, 1);

  const r2 = await processPushBatch(client, {
    teamId: 'team_1',
    userId: 'user_a',
    ops: [createOp],
  });
  assert.deepEqual(r2[0], r1[0]);
  assert.equal(client.incidents.size, 1);
});

test('chained offline edits from same client do not self-conflict', async () => {
  const client = new FakePgClient();
  await processPushBatch(client, {
    teamId: 'team_1',
    userId: 'user_a',
    ops: [
      {
        op_id: 'op-create',
        entity_type: 'incident',
        entity_id: 'inc-chain',
        op_type: 'create',
        changed_fields: { title: 'Initial', priority: 'low', status: 'open' },
        created_at: '2026-01-01T10:00:00.000Z',
      },
      {
        op_id: 'op-edit-1',
        entity_type: 'incident',
        entity_id: 'inc-chain',
        op_type: 'update',
        changed_fields: { title: 'Edited once' },
        base_versions: { title_ver: 1 },
        created_at: '2026-01-01T10:01:00.000Z',
      },
      {
        op_id: 'op-edit-2',
        entity_type: 'incident',
        entity_id: 'inc-chain',
        op_type: 'update',
        changed_fields: { title: 'Edited twice' },
        base_versions: { title_ver: 1 },
        created_at: '2026-01-01T10:02:00.000Z',
      },
    ],
  });

  const saved = client.incidents.get('inc-chain');
  assert.equal(saved.title, 'Edited twice');
  assert.equal(saved.title_ver, 3);
});

test('non-overlapping field edits auto-merge cleanly; same-field edit conflicts', async () => {
  const client = new FakePgClient();
  await processPushBatch(client, {
    teamId: 'team_1',
    userId: 'user_a',
    ops: [
      {
        op_id: 'op-c',
        entity_type: 'incident',
        entity_id: 'inc-merge',
        op_type: 'create',
        changed_fields: {
          title: 'Panel offline',
          description: 'Original',
          priority: 'medium',
          status: 'open',
        },
        created_at: '2026-01-01T10:00:00.000Z',
      },
    ],
  });

  // User A updates title (title_ver: 1 -> 2)
  const resA = await processPushBatch(client, {
    teamId: 'team_1',
    userId: 'user_a',
    ops: [
      {
        op_id: 'op-a-title',
        entity_type: 'incident',
        entity_id: 'inc-merge',
        op_type: 'update',
        changed_fields: { title: 'Panel offline (Bldg 2)' },
        base_versions: { title_ver: 1 },
        created_at: '2026-01-01T10:01:00.000Z',
      },
    ],
  });
  assert.equal(resA[0].status, 'applied');

  // User B updates priority (non-overlapping) -> auto-merges!
  const resBPrio = await processPushBatch(client, {
    teamId: 'team_1',
    userId: 'user_b',
    ops: [
      {
        op_id: 'op-b-prio',
        entity_type: 'incident',
        entity_id: 'inc-merge',
        op_type: 'update',
        changed_fields: { priority: 'critical' },
        base_versions: { priority_ver: 1 },
        created_at: '2026-01-01T10:02:00.000Z',
      },
    ],
  });
  assert.equal(resBPrio[0].status, 'applied');
  assert.equal(client.incidents.get('inc-merge').title, 'Panel offline (Bldg 2)');
  assert.equal(client.incidents.get('inc-merge').priority, 'critical');

  // User B updates title with stale base_version 1 -> conflict!
  const resBConflict = await processPushBatch(client, {
    teamId: 'team_1',
    userId: 'user_b',
    ops: [
      {
        op_id: 'op-b-title-conflict',
        entity_type: 'incident',
        entity_id: 'inc-merge',
        op_type: 'update',
        changed_fields: { title: 'Panel offline (Bldg 4)' },
        base_versions: { title_ver: 1 },
        created_at: '2026-01-01T10:03:00.000Z',
      },
    ],
  });
  assert.equal(resBConflict[0].status, 'conflict');
  assert.equal(resBConflict[0].conflicts[0].field_name, 'title');
  assert.equal(resBConflict[0].conflicts[0].server_value, 'Panel offline (Bldg 2)');
  assert.equal(resBConflict[0].conflicts[0].local_value, 'Panel offline (Bldg 4)');
  assert.equal(resBConflict[0].conflicts[0].server_version, 2);
});

test('invalid status transition is rejected with clear reason', async () => {
  const client = new FakePgClient();
  await processPushBatch(client, {
    teamId: 'team_1',
    userId: 'user_a',
    ops: [
      {
        op_id: 'op-c2',
        entity_type: 'incident',
        entity_id: 'inc-status',
        op_type: 'create',
        changed_fields: { title: 'Gate stuck', status: 'open' },
      },
    ],
  });

  const res = await processPushBatch(client, {
    teamId: 'team_1',
    userId: 'user_a',
    ops: [
      {
        op_id: 'op-bad-status',
        entity_type: 'incident',
        entity_id: 'inc-status',
        op_type: 'update',
        changed_fields: { status: 'closed' },
        base_versions: { status_ver: 1 },
      },
    ],
  });
  assert.equal(res[0].status, 'rejected');
  assert.match(res[0].error_reason, /open -> closed/);
});

test('tombstone delete and append-only comments appear in cursor pull', async () => {
  const client = new FakePgClient();
  await processPushBatch(client, {
    teamId: 'team_1',
    userId: 'user_a',
    ops: [
      {
        op_id: 'op-c3',
        entity_type: 'incident',
        entity_id: 'inc-del',
        op_type: 'create',
        changed_fields: { title: 'Temp sensor', status: 'open' },
      },
      {
        op_id: 'op-comment',
        entity_type: 'comment',
        entity_id: 'cmt-1',
        op_type: 'create',
        changed_fields: {
          incident_id: 'inc-del',
          author: 'user_a',
          body: 'Checked wiring.',
        },
      },
      {
        op_id: 'op-del',
        entity_type: 'incident',
        entity_id: 'inc-del',
        op_type: 'delete',
        base_versions: { delete_ver: 1 },
      },
    ],
  });

  const pulled = await pullChanges(client, { teamId: 'team_1', cursor: 0 });
  assert.equal(pulled.incidents.length, 1);
  assert.equal(pulled.incidents[0].is_deleted, true);
  assert.equal(pulled.incidents[0].delete_ver, 2);
  assert.equal(pulled.comments.length, 1);
  assert.equal(pulled.latest_cursor, 3);
});

test('Express routes respond properly for health, push, and pull', async () => {
  const client = new FakePgClient();
  const app = createApp({
    query: async () => ({ rows: [{ '?column?': 1 }] }),
    withTransaction: (fn) => fn(client),
  });

  const server = app.listen(0);
  const port = server.address().port;
  const baseUrl = `http://127.0.0.1:${port}`;

  try {
    const health = await fetch(`${baseUrl}/health`).then((r) => r.json());
    assert.equal(health.status, 'ok');

    const pushRes = await fetch(`${baseUrl}/sync/push`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'X-User-Id': 'user_a',
        'X-Team-Id': 'team_1',
      },
      body: JSON.stringify({
        ops: [
          {
            op_id: 'http-op-1',
            entity_type: 'incident',
            entity_id: 'http-inc-1',
            op_type: 'create',
            changed_fields: { title: 'HTTP Test Incident', priority: 'medium', status: 'open' },
          },
        ],
      }),
    }).then((r) => r.json());

    assert.equal(pushRes.results[0].status, 'applied');

    const pullRes = await fetch(`${baseUrl}/sync/pull?cursor=0`, {
      headers: { 'X-Team-Id': 'team_1' },
    }).then((r) => r.json());

    assert.equal(pullRes.incidents.length, 1);
    assert.equal(pullRes.incidents[0].title, 'HTTP Test Incident');
    assert.equal(pullRes.latest_cursor, 1);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
});
